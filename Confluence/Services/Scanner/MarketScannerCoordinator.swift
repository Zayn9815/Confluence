import Foundation
import Observation
import SwiftUI
import SignalEngine

public struct RuntimeDiagnosticsHealthSnapshot: Sendable, Equatable {
    public let capturedAt: Date
    public let persistence: PersistenceHealthSnapshot
    public let pendingDiagnosticLogs: Int
    public let livePrice: LivePriceTelemetrySnapshot
    public let liveOrderFlow: LiveOrderFlowTelemetrySnapshot
    public let networkPath: NetworkPathProfile
    public let scanConcurrencyBudget: ScanConcurrencyBudget
    public let strategyEvidenceCacheCount: Int
    public let isReleasePollingBoostActive: Bool
    public let healthyFeedCount: Int
    public let totalFeedCount: Int

    public init(
        capturedAt: Date = Date(),
        persistence: PersistenceHealthSnapshot,
        pendingDiagnosticLogs: Int,
        livePrice: LivePriceTelemetrySnapshot,
        liveOrderFlow: LiveOrderFlowTelemetrySnapshot,
        networkPath: NetworkPathProfile,
        scanConcurrencyBudget: ScanConcurrencyBudget,
        strategyEvidenceCacheCount: Int,
        isReleasePollingBoostActive: Bool,
        healthyFeedCount: Int,
        totalFeedCount: Int
    ) {
        self.capturedAt = capturedAt
        self.persistence = persistence
        self.pendingDiagnosticLogs = pendingDiagnosticLogs
        self.livePrice = livePrice
        self.liveOrderFlow = liveOrderFlow
        self.networkPath = networkPath
        self.scanConcurrencyBudget = scanConcurrencyBudget
        self.strategyEvidenceCacheCount = strategyEvidenceCacheCount
        self.isReleasePollingBoostActive = isReleasePollingBoostActive
        self.healthyFeedCount = healthyFeedCount
        self.totalFeedCount = totalFeedCount
    }
}

/// Thin `@MainActor @Observable` facade coordinating the 6 single-responsibility scanner modules
/// (`ScanExecutionEngine`, `CalibrationAnalyticsStore`, `MacroNewsCoordinator`, `NotificationInboxStore`,
/// `MarketDataCacheAndReplayService`, `BackgroundScanScheduler`) while preserving 100% UI/App/Test API compatibility.
@MainActor
@Observable
public final class MarketScannerCoordinator {
    public static let backgroundTaskIdentifier = BackgroundScanScheduler.backgroundTaskIdentifier
    public static let manualScanDebounceSeconds: TimeInterval = BackgroundScanScheduler.manualScanDebounceSeconds
    public static let macroNewsRefreshTTLSeconds: TimeInterval = MacroNewsCoordinator.refreshTTLSeconds
    public static let maxScanAssetConcurrency: Int = ScanExecutionEngine.maxScanAssetConcurrency
    public static let maxCachedBarsPerSymbol: Int = ScanExecutionEngine.maxCachedBarsPerSymbol
    public static let noStrategiesEnabledMessage = "Enable at least 1 strategy in Signal Rules & AI before scanning."

    public var settings: AppSettingsStore
    public let store: ConfluenceDataStore
    public let diagnosticLog: DiagnosticLogStore
    public let crashLogStore: CrashLogStore
    public let livePriceService: LivePriceService
    public let liveOrderFlowService: LiveOrderFlowService
    public let journalCoordinator: SignalJournalCoordinator

    public let scanEngine: ScanExecutionEngine
    public let calibrationStore: CalibrationAnalyticsStore
    public let macroNewsCoordinator: MacroNewsCoordinator
    public let notificationInbox: NotificationInboxStore
    public let marketDataCache: MarketDataCacheAndReplayService
    public let backgroundScheduler: BackgroundScanScheduler

    // MARK: - Feed, Macro & Live Scan Observable State

    public var signals: [TradeSignal] = [] { didSet { signalsMutationVersion &+= 1 } }
    public var activeTraps: [BehavioralTrap] = []
    public var calendarEvents: [EconomicEvent] = [] { didSet { calendarMutationVersion &+= 1 } }
    public var calendarClusters: [MacroClusterImpulse] = []
    public var calendarSourceLabel: String = "Not Scanned Yet"
    public var breakingNews: [BreakingNewsItem] = []
    public var fearGreed: FearGreedSnapshot?
    public var correlationWarningsByFingerprint: [String: [CorrelationPairWarning]] = [:]
    public var netExposureSummary: NetExposureSummary = NetExposureSummary(exposures: [], concentratedClusters: [], totalStrongSignals: 0)
    public private(set) var signalsMutationVersion: Int = 0
    public private(set) var calendarMutationVersion: Int = 0

    public var isScanning: Bool = false
    public var scanProgressByMarket: [MarketClass: String] = [:]
    public private(set) var scanProgressCompletedCount: Int = 0
    public private(set) var scanProgressTotalCount: Int = 0
    public private(set) var scanProgressCurrentSymbol: String? = nil
    public private(set) var isReleasePollingBoostActive: Bool = false
    public private(set) var mtfSnapshotsBySymbol: [String: MTFConfluenceSnapshot] = [:]
    public private(set) var latestDiagnosticsHealth: RuntimeDiagnosticsHealthSnapshot? = nil

    public var lastScanError: String?
    public var scanBlockedMessage: String?
    public var newlyArrivedSignalIds: Set<String> = []
    public var feedHealthResults: [FeedHealthEntry] = []
    public var isCheckingHealth: Bool = false
    public var geminiDailyCallsUsed: Int = 0
    public var discoveredAIModels: [AIProviderOption: [AIModelInfo]] = [:]
    public var isTestingAIKey: Bool = false
    public var aiKeyTestMessage: String? = nil

    /// Legacy manual journal property kept empty for UI compatibility (zero eager runtime SwiftData fetches).
    public var journalEntries: [JournalEntrySnapshot] { [] }

    // MARK: - @ObservationIgnored Internal Caches & Task Handles

    @ObservationIgnored private var cachedDisplaySignals: [TradeSignal] = []
    @ObservationIgnored private var cachedDisplaySignalsUsedClusterCap: Bool = false
    @ObservationIgnored private var cachedDisplaySignalsVersion: Int = -1
    @ObservationIgnored private var dismissedSignalFingerprints: Set<String> = []
    @ObservationIgnored internal var cachedClosedCandlesBySymbol: [String: [Candle]] = [:] { didSet { signalsMutationVersion &+= 1 } }
    @ObservationIgnored private var isSceneForegroundActive: Bool = false
    @ObservationIgnored private nonisolated(unsafe) var activeScanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration: UInt64 = 0
    @ObservationIgnored private nonisolated(unsafe) var reevaluationTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var macroObserverTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var releaseActualsPollTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var mtfWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var evidencePrefetchTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var mtfRefreshTask: Task<Void, Never>?

    // MARK: - Forwarded Observable Properties (Preserves Fine-Grained Sub-Store Tracking & @Bindable)

    public var headlineCalibrationSummary: CalibrationSummary { get { calibrationStore.headlineCalibrationSummary } set { calibrationStore.headlineCalibrationSummary = newValue } }
    public var calibrationSummary: CalibrationSummary { get { calibrationStore.calibrationSummary } set { calibrationStore.calibrationSummary = newValue } }
    public var confidenceCalibrator: ConfidenceCalibrator { get { calibrationStore.confidenceCalibrator } set { calibrationStore.confidenceCalibrator = newValue } }
    public var outcomeRecords: [SignalOutcomeRecord] { get { calibrationStore.outcomeRecords } set { calibrationStore.outcomeRecords = newValue } }
    public var outcomeBySignalId: [String: SignalOutcomeRecord] { get { calibrationStore.outcomeBySignalId } set { calibrationStore.outcomeBySignalId = newValue } }
    public var strategyBreakdowns: [StrategyDiagnosticBreakdown] { get { calibrationStore.strategyBreakdowns } set { calibrationStore.strategyBreakdowns = newValue } }
    public var tradeLedger: [TradeLedgerSnapshot] { get { calibrationStore.tradeLedger } set { calibrationStore.tradeLedger = newValue } }
    public var tradeLedgerVersion: Int { calibrationStore.tradeLedgerVersion }
    public var trapLogs: [TrapLogSnapshot] { get { calibrationStore.trapLogs } set { calibrationStore.trapLogs = newValue } }
    public var journalSectionStats: [JournalSectionStat] { get { calibrationStore.journalSectionStats } set { calibrationStore.journalSectionStats = newValue } }
    public var originWinRates: [OriginWinRateStat] { get { calibrationStore.originWinRates } set { calibrationStore.originWinRates = newValue } }
    public var strengthBuckets: [StrengthBucketStat] { get { calibrationStore.strengthBuckets } set { calibrationStore.strengthBuckets = newValue } }
    public var profileWinRateComparison: ProfileWinRateComparison { get { calibrationStore.profileWinRateComparison } set { calibrationStore.profileWinRateComparison = newValue } }
    public var cryptoOrderFlowEdgeDelta: CryptoOrderFlowEdgeDelta { get { calibrationStore.cryptoOrderFlowEdgeDelta } set { calibrationStore.cryptoOrderFlowEdgeDelta = newValue } }
    public var traderPsychologyReport: TraderPsychologyCoachReport { get { calibrationStore.traderPsychologyReport } set { calibrationStore.traderPsychologyReport = newValue } }
    public var reliabilityBins: [ReliabilityBinStat] { calibrationStore.reliabilityBins }
    public var calibrationDriftReport: CalibrationDriftReport? { calibrationStore.calibrationDriftReport }
    public var regimeKillzoneHeatmap: [RegimeKillzoneCellStat] { calibrationStore.regimeKillzoneHeatmap }

    public var notifications: [NotificationItemSnapshot] { get { notificationInbox.notifications } set { notificationInbox.notifications = newValue } }
    public var unreadNotificationCount: Int { get { notificationInbox.unreadNotificationCount } set { notificationInbox.unreadNotificationCount = newValue } }
    public var isNotificationInboxPresented: Bool { get { notificationInbox.isNotificationInboxPresented } set { notificationInbox.isNotificationInboxPresented = newValue } }
    public var pendingDeepLink: NavigationDeepLink? { get { notificationInbox.pendingDeepLink } set { notificationInbox.pendingDeepLink = newValue } }
    public var highlightedSignalFingerprint: String? { get { notificationInbox.highlightedSignalFingerprint } set { notificationInbox.highlightedSignalFingerprint = newValue } }
    public var highlightedNewsEventID: String? { get { notificationInbox.highlightedNewsEventID } set { notificationInbox.highlightedNewsEventID = newValue } }
    public var scheduledPreNewsCount: Int { get { notificationInbox.scheduledPreNewsCount } set { notificationInbox.scheduledPreNewsCount = newValue } }
    public var notificationStatusDescription: String { get { notificationInbox.notificationStatusDescription } set { notificationInbox.notificationStatusDescription = newValue } }
    public var activeBanner: FloatingAlertBanner? { get { notificationInbox.activeBanner } set { notificationInbox.activeBanner = newValue } }
    public var quietHoursDigest: QuietHoursDigestSummary? { notificationInbox.quietHoursDigest }

    public var lastScanDate: Date? { get { backgroundScheduler.lastScanDate } set { backgroundScheduler.lastScanDate = newValue } }
    public var nextScheduledScanEpochSeconds: TimeInterval? { get { backgroundScheduler.nextScheduledScanEpochSeconds } set { backgroundScheduler.nextScheduledScanEpochSeconds = newValue } }

    public var scanUsageEstimate: ScanUsageEstimate {
        ScanSchedulePolicy.estimateDailyUsage(
            symbolCount: max(1, settings.activeWatchlistAssets.count),
            configuredMinutes: settings.payload.autoScanIntervalMinutes,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    // MARK: - Initialization

    public init(settings: AppSettingsStore, store: ConfluenceDataStore) {
        self.settings = settings
        self.store = store
        let diagLog = DiagnosticLogStore(store: store)
        self.diagnosticLog = diagLog
        self.crashLogStore = CrashLogStore(store: store)

        let http = URLSessionHTTPClient()
        let reachability = NetworkReachabilityMonitor()
        let cryptoRouter = CryptoOHLCVRouter(http: http)
        let tradFiRouter = TradFiOHLCVRouter(http: http)
        let okxPositioning = OKXPositioningAdapter(http: http)
        let cryptoPositioningRouter = CryptoPositioningRouter(http: http, okxAdapter: okxPositioning)
        let cftcCOT = CFTCCOTAdapter(http: http)
        let ofAdapter = CryptoOrderFlowAdapter(http: http)
        let calendarService = EconomicCalendarService(http: http)
        let newsService = BreakingNewsService(http: http)
        let geminiClient = GeminiJudgeClient(http: http)
        let deepseekClient = OpenAICompatibleJudgeClient(provider: .deepseek, http: http)
        let openRouterClient = OpenAICompatibleJudgeClient(provider: .openrouter, http: http)

        self.livePriceService = LivePriceService(http: http)
        self.liveOrderFlowService = LiveOrderFlowService(adapter: ofAdapter)
        self.journalCoordinator = SignalJournalCoordinator(store: store, runInitialLoad: false)
        self.liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)

        self.scanEngine = ScanExecutionEngine(
            http: http, reachability: reachability, cryptoRouter: cryptoRouter, tradFiRouter: tradFiRouter,
            okxPositioning: okxPositioning, cftcCOT: cftcCOT, orderFlowAdapter: ofAdapter,
            geminiClient: geminiClient, deepseekClient: deepseekClient, openRouterClient: openRouterClient,
            calendarService: calendarService, newsService: newsService,
            cryptoPositioningRouter: cryptoPositioningRouter
        )
        self.calibrationStore = CalibrationAnalyticsStore()
        self.macroNewsCoordinator = MacroNewsCoordinator(
            http: http, calendarService: calendarService, newsService: newsService,
            cryptoRouter: cryptoRouter, tradFiRouter: tradFiRouter, okxPositioning: okxPositioning,
            cftcCOT: cftcCOT, orderFlowAdapter: ofAdapter, geminiClient: geminiClient,
            deepseekClient: deepseekClient, openRouterClient: openRouterClient,
            cryptoPositioningRouter: cryptoPositioningRouter
        )
        self.notificationInbox = NotificationInboxStore(store: store, diagnosticLog: diagLog)
        self.marketDataCache = MarketDataCacheAndReplayService(http: http, cryptoRouter: cryptoRouter, tradFiRouter: tradFiRouter)
        self.backgroundScheduler = BackgroundScanScheduler()

        self.journalCoordinator.onStatsChanged = { [weak self] in
            guard let self else { return }
            self.recomputeCalibration()
            self.acquireActivePositionsLiveFeed()
        }
        self.journalCoordinator.onDiagnosticWarning = { [weak self] msg in
            self?.diagnosticLog.log(.warn, category: .engine, message: msg)
        }

        self.notificationInbox.wireNotificationRouter()
        syncLiveFeedModesFromSettings()
        livePriceService.onQuoteReceived = { [weak self] quote in self?.handleLivePriceTick(quote) }
        reachability.setOnNetworkRestored { [weak self] in
            Task { @MainActor [weak self] in
                self?.livePriceService.notifyNetworkRestored()
            }
        }
        loadPersistedState()
    }

    deinit {
        activeScanTask?.cancel()
        reevaluationTask?.cancel()
        macroObserverTask?.cancel()
        releaseActualsPollTask?.cancel()
        mtfWatchdogTask?.cancel()
        evidencePrefetchTask?.cancel()
        mtfRefreshTask?.cancel()
    }

    // MARK: - Preserved Static Forwarding Helpers

    internal nonisolated static func fetchPositioningFeeds(
        asset: AssetDescriptor,
        entryTF: Timeframe,
        positioningOn: Bool,
        enabledStrategies: Set<StrategyID>,
        okxPositioning: OKXPositioningAdapter,
        cftcCOT: CFTCCOTAdapter
    ) async -> (okx: OKXDerivativesSnapshot?, cot: [CFTCCOTRecord]) {
        await ScanExecutionEngine.fetchPositioningFeeds(
            asset: asset, entryTF: entryTF, positioningOn: positioningOn,
            enabledStrategies: enabledStrategies, okxPositioning: okxPositioning, cftcCOT: cftcCOT
        )
    }

    internal nonisolated static func resolveServerClock(
        verifiedClockSkewSeconds: TimeInterval?,
        nowLocalEpochSeconds: TimeInterval,
        fallbackClockSkewSeconds: TimeInterval
    ) -> (serverNow: TimeInterval, clockSkew: TimeInterval) {
        ScanExecutionEngine.resolveServerClock(
            verifiedClockSkewSeconds: verifiedClockSkewSeconds,
            nowLocalEpochSeconds: nowLocalEpochSeconds,
            fallbackClockSkewSeconds: fallbackClockSkewSeconds
        )
    }

    public nonisolated static func buildReplayWindow(
        preEntryCandles: [Candle],
        subsequentCandles: [Candle],
        exitEpochSeconds: TimeInterval?,
        timeframe: Timeframe
    ) -> [Candle] {
        MarketDataCacheAndReplayService.buildReplayWindow(
            preEntryCandles: preEntryCandles,
            subsequentCandles: subsequentCandles,
            exitEpochSeconds: exitEpochSeconds,
            timeframe: timeframe
        )
    }

    // MARK: - Persistence Hydration & Scene Lifecycle

    public func loadPersistedState() {
        self.dismissedSignalFingerprints = store.fetchDismissedSignalFingerprints()
        self.signals = store.fetchSignals(limit: 150, includeDismissed: false)
        self.calibrationStore.outcomeRecords = store.fetchOutcomeRecords()
        self.calibrationStore.tradeLedger = store.fetchTradeLedger(limit: 300)
        self.calibrationStore.trapLogs = store.fetchTrapLogs(limit: 300)
        self.journalCoordinator.runLookaheadQuarantineMigrationIfNeeded()
        self.journalCoordinator.loadFromStore()
        recomputeCalibration()
        recomputeCorrelations()
        reloadNotifications()
        notificationInbox.refreshQuietHoursDigest(config: settings.payload.alertRules.quietHours)
        for sig in signals {
            if let lastClose = sig.recentCandles.last?.close {
                livePriceService.seedReferenceClose(lastClose, for: sig.symbol)
            }
        }
        acquireActivePositionsLiveFeed()
        scheduleMTFRefresh()
        Task { [weak self] in
            guard let self else { return }
            self.geminiDailyCallsUsed = await self.scanEngine.dailyAIUsageCount()
            await self.refreshNotificationStatus()
        }
    }

    private func applyDashboardSnapshot(_ snapshot: PersistedDashboardSnapshot) {
        self.dismissedSignalFingerprints = snapshot.dismissedSignalFingerprints
        self.signals = snapshot.feedSignals
        self.calibrationStore.outcomeRecords = snapshot.outcomeRecords
        self.calibrationStore.tradeLedger = snapshot.tradeLedger
        self.calibrationStore.trapLogs = snapshot.trapLogs
        self.journalCoordinator.applyLoadedEntries(snapshot.trackedJournalEntries)
        self.notificationInbox.applySnapshot(items: snapshot.notifications, unreadCount: snapshot.unreadNotificationCount)
        self.notificationInbox.refreshQuietHoursDigest(config: settings.payload.alertRules.quietHours)
        self.calibrationStore.recompute(
            signalsByFingerprint: snapshot.allSignalsByFingerprint,
            trackedEntries: snapshot.trackedJournalEntries,
            filter: settings.buildCalibrationFilterConfig(),
            activeProfile: settings.activeStrategyProfile,
            entryTimeframe: settings.payload.entryTimeframe
        )
        recomputeCorrelations()
        acquireActivePositionsLiveFeed()
    }

    public func syncLiveFeedModesFromSettings() {
        livePriceService.updateModes(tradFi: settings.payload.tradFiLiveFeedMode, crypto: settings.payload.cryptoLiveFeedMode)
    }

    public func handleScenePhaseActive(_ isActive: Bool) {
        isSceneForegroundActive = isActive
        SignalSoundEngine.shared.setForegroundActive(isActive)
        livePriceService.setForegroundActive(isActive)
        liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)
        liveOrderFlowService.setForegroundActive(isActive)
        if isActive {
            syncLiveFeedModesFromSettings()
            acquireActivePositionsLiveFeed()
            notificationInbox.refreshQuietHoursDigest(config: settings.payload.alertRules.quietHours)
            scheduleReleaseActualsPollingIfNeeded()
            restartMTFWatchdogLoopIfNeeded()
            Task { [weak self] in
                guard let self else { return }
                let liveMap = self.currentLivePricesMap()
                var candlesByTF = await self.marketDataCache.allCandlesByTimeframe()
                let entryTF = self.settings.payload.entryTimeframe
                for (sym, bars) in self.cachedClosedCandlesBySymbol where !bars.isEmpty {
                    candlesByTF[entryTF, default: [:]][sym] = bars
                }
                for (tf, barsMap) in candlesByTF {
                    await self.journalCoordinator.reconcileClosedCandles(candlesBySymbol: barsMap, candlesTimeframe: tf, livePrices: liveMap)
                }
            }
            scanOnOpenIfDue()
            restartAutoScanLoop()
        } else {
            stopAutoScanLoop()
            releaseActualsPollTask?.cancel()
            releaseActualsPollTask = nil
            isReleasePollingBoostActive = false
            mtfWatchdogTask?.cancel()
            mtfWatchdogTask = nil
            evidencePrefetchTask?.cancel()
            evidencePrefetchTask = nil
            diagnosticLog.flushPendingLogs()
            TradingViewWebSessionManager.shared.flushCookieVaultOnBackground()
        }
    }

    public func acquireActivePositionsLiveFeed() {
        let trackedSyms = journalCoordinator.openTrackedSymbols
        if trackedSyms.isEmpty {
            livePriceService.release(owner: "positions_monitor")
        } else {
            livePriceService.acquire(owner: "positions_monitor", symbols: trackedSyms)
        }
    }

    internal func currentLivePricesMap(nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) -> [String: Double] {
        var map: [String: Double] = [:]
        for (sym, q) in livePriceService.quotes {
            guard q.price.isFinite, q.price > 0, q.asOfEpochSeconds.isFinite, q.asOfEpochSeconds > 0,
                  q.freshness(nowEpochSeconds: nowEpochSeconds) != .offline else { continue }
            map[sym] = q.price
        }
        return map
    }

    public func handleLivePriceTick(_ quote: LivePriceQuote) { journalCoordinator.enqueueLiveQuote(quote) }

    public func trimNonVisibleCaches() {
        let keepSymbols = Set(signals.map(\.symbol)).union(journalCoordinator.openTrackedSymbols)
        cachedClosedCandlesBySymbol = cachedClosedCandlesBySymbol.reduce(into: [:]) { acc, pair in
            if keepSymbols.contains(pair.key) { acc[pair.key] = Array(pair.value.suffix(MarketDataCacheAndReplayService.trimmedBarsPerKey)) }
        }
        Task { [marketDataCache, macroNewsCoordinator] in
            await marketDataCache.trimNonVisibleCaches(keepSymbols: keepSymbols)
            await macroNewsCoordinator.clearPositioningCache()
        }
        diagnosticLog.log(.info, category: .engine, message: "Memory warning received: trimmed non-visible candle/order-flow caches.")
    }

    // MARK: - Scan Execution, Timeframe Switching & Scheduling

    private func reserveScanGeneration(forceRestart: Bool) -> UInt64? {
        if !forceRestart && isScanning { return nil }
        if forceRestart { activeScanTask?.cancel(); activeScanTask = nil }
        scanGeneration &+= 1
        isScanning = true
        return scanGeneration
    }

    public func handleEntryTimeframeChanged(to newTF: Timeframe) {
        guard settings.payload.entryTimeframe != newTF || !isScanning else { return }
        if isScanning { diagnosticLog.log(.warn, category: .engine, message: "Cancelling in-flight scan due to timeframe switch -> \(newTF.displayLabel).") }
        settings.payload.entryTimeframe = newTF
        let safeHTF = AppSettingsStore.effectiveHTFTimeframe(for: newTF, configured: settings.payload.htfTimeframe)
        if settings.payload.htfTimeframe != safeHTF { settings.payload.htfTimeframe = safeHTF }
        cachedClosedCandlesBySymbol.removeAll(keepingCapacity: true)
        guard let reservedGen = reserveScanGeneration(forceRestart: true) else { return }
        backgroundScheduler.markManualScanStarted()
        activeScanTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, reservedGen == self.scanGeneration else { return }
            await self.marketDataCache.clearAllCandles()
            guard !Task.isCancelled, reservedGen == self.scanGeneration else { return }
            _ = await self.runScanAndReportSuccess(isBackground: false, reservedGeneration: reservedGen)
        }
    }

    public func startScan(isBackground: Bool = false, forceRestart: Bool = false) {
        if !isBackground && !forceRestart && (isScanning || !backgroundScheduler.canStartManualScan()) { return }
        if forceRestart && isScanning { diagnosticLog.log(.warn, category: isBackground ? .background : .engine, message: "Cancelling in-flight scan to restart.") }
        guard let reservedGen = reserveScanGeneration(forceRestart: forceRestart) else { return }
        if !isBackground { backgroundScheduler.markManualScanStarted() }
        activeScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.runScanAndReportSuccess(isBackground: isBackground, reservedGeneration: reservedGen)
        }
    }

    /// Public `Void`-returning scan entry point (strictly preserved for SwiftUI `.refreshable`).
    public func scanAllMarkets(isBackground: Bool = false) async {
        _ = await runScanAndReportSuccess(isBackground: isBackground, reservedGeneration: nil)
    }

    internal func runScanAndReportSuccess(isBackground: Bool, reservedGeneration: UInt64? = nil) async -> Bool {
        let generation: UInt64
        if let reserved = reservedGeneration {
            guard reserved == scanGeneration else { return false }
            generation = reserved
        } else {
            guard let reserved = reserveScanGeneration(forceRestart: false) else { return false }
            generation = reserved
        }
        defer {
            if generation == scanGeneration {
                isScanning = false
                scanProgressCurrentSymbol = nil
            }
        }

        guard !settings.payload.enabledStrategies.isEmpty else {
            lastScanError = Self.noStrategiesEnabledMessage
            if !isBackground { scanBlockedMessage = Self.noStrategiesEnabledMessage }
            diagnosticLog.log(.warn, category: isBackground ? .background : .engine, message: "Scan skipped: 0 strategies enabled.")
            return false
        }
        guard scanEngine.isOnline else {
            lastScanError = "Device is offline."
            diagnosticLog.log(.warn, category: isBackground ? .background : .engine, message: "Scan skipped: device is offline.")
            return false
        }

        lastScanError = nil; newlyArrivedSignalIds = []; scanProgressByMarket = [:]
        scanProgressCompletedCount = 0; scanProgressTotalCount = 0; scanProgressCurrentSymbol = nil
        let scanStart = Date()
        let assets = settings.activeWatchlistAssets
        diagnosticLog.log(.info, category: isBackground ? .background : .engine, message: "Started \(isBackground ? "background" : "foreground") scan (\(assets.count) assets).")

        let macroWait: TimeInterval = isBackground ? 12.0 : ((settings.payload.economicCalendarEnabled && calendarEvents.isEmpty) ? 2.5 : 0.0)
        if let macroRes = await macroNewsCoordinator.refreshIfStale(
            calendarEnabled: settings.payload.economicCalendarEnabled,
            breakingNewsEnabled: settings.payload.breakingNewsRadarEnabled,
            calendarCurrentlyEmpty: calendarEvents.isEmpty,
            maxWaitSeconds: macroWait
        ) {
            macroObserverTask?.cancel()
            macroObserverTask = nil
            await applyMacroRefreshResult(macroRes, isBackground: isBackground)
        } else if !isBackground {
            macroObserverTask?.cancel()
            macroObserverTask = Task { @MainActor [weak self] in
                guard let self,
                      !Task.isCancelled,
                      let late = await self.macroNewsCoordinator.awaitActiveRefresh(),
                      !Task.isCancelled
                else { return }
                await self.applyMacroRefreshResult(late, isBackground: false)
            }
        }
        guard !Task.isCancelled, generation == scanGeneration else { return false }

        let engineConfig = settings.buildEngineConfig(reliabilityWeights: calibrationStore.currentReliabilityWeights())
        let dedupHistory = await store.recentDeduplicationHistoryAsync()
        let entryTF = settings.payload.entryTimeframe
        let htfTF = engineConfig.htfTimeframe
        let aiKey = await KeychainStore.shared.read(settings.payload.aiProvider.keychainKey)
        let enabledAssets = MarketClass.allCases.filter { settings.payload.enabledMarkets.contains($0) }.flatMap { m in assets.filter { $0.marketClass == m } }
        let existingGenByFP = Dictionary(signals.compactMap { $0.generatedAtEpochSeconds.isFinite && $0.generatedAtEpochSeconds > 0 ? ($0.fingerprint, $0.generatedAtEpochSeconds) : nil }, uniquingKeysWith: { first, _ in first })

        let request = ScanBatchRequest(
            generation: generation, isBackground: isBackground, assets: enabledAssets,
            entryTF: entryTF, htfTF: htfTF, cryptoPrimary: settings.payload.cryptoPrimaryExchange,
            tradFiPref: settings.payload.tradFiProviderPreference, positioningOn: settings.payload.positioningFeedsEnabled,
            engineConfig: engineConfig, calendarEvents: calendarEvents, breakingNews: breakingNews, fearGreed: fearGreed,
            dedupHistory: dedupHistory, existingGeneratedAtByFP: existingGenByFP, dismissedFingerprints: dismissedSignalFingerprints,
            calibrator: calibrationStore.confidenceCalibrator, aiEnabled: settings.payload.geminiEnabled,
            aiProvider: settings.payload.aiProvider, aiAPIKey: aiKey, aiModelID: settings.payload.aiModelID,
            aiDailyLimit: settings.payload.geminiDailyCallLimit, aiConfirmThreshold: settings.payload.geminiConfirmationThreshold
        )

        scanProgressCompletedCount = 0
        scanProgressTotalCount = enabledAssets.count
        scanProgressCurrentSymbol = enabledAssets.first?.symbol

        let logHook = makeProviderLogHook(prefix: nil)
        let result = await scanEngine.executeScan(
            request,
            onProgress: { [weak self] market, done, total in
                Task { @MainActor [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.scanProgressByMarket[market] = done == 0 ? "Scanning 0/\(total)..." : "\(done)/\(total) done"
                }
            },
            onLog: logHook,
            onAssetProgress: { [weak self] completed, total, symbol in
                Task { @MainActor [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.scanProgressCompletedCount = completed
                    self.scanProgressTotalCount = total
                    self.scanProgressCurrentSymbol = symbol
                }
            }
        )

        feedHealthResults = result.feedHealthSnapshot
        for (sev, cat, msg) in result.diagnosticLogs { diagnosticLog.log(sev, category: cat, message: msg) }
        if let calls = result.aiDailyCallsUsed { self.geminiDailyCallsUsed = calls }
        if result.abortedOffline { self.lastScanError = "Device went offline during scan."; return false }
        guard !result.wasCancelled, !Task.isCancelled, generation == scanGeneration else { return false }

        await marketDataCache.storeBatch(closedBySymbol: result.sanitizedClosedBySymbol, timeframe: entryTF, providerBySymbol: result.providerBySymbol)
        await marketDataCache.storeBatch(closedBySymbol: result.sanitizedHTFBySymbol, timeframe: htfTF, providerBySymbol: result.providerBySymbol)
        await marketDataCache.storeOrderFlowBatch(result.orderFlowBySymbol)
        await macroNewsCoordinator.updatePositioningCache(result.positioningBySymbol)
        for (sym, bars) in result.sanitizedClosedBySymbol {
            if let lastClose = bars.last?.close, lastClose.isFinite, lastClose > 0 { livePriceService.seedReferenceClose(lastClose, for: sym) }
        }
        self.cachedClosedCandlesBySymbol = result.sanitizedClosedBySymbol

        let persistedSignals = await store.upsertSignalsAsync(result.scannedSignals)
        let persistedByFP = Dictionary(persistedSignals.map { ($0.fingerprint, $0) }, uniquingKeysWith: { _, latest in latest })
        for arrival in result.newlyArrivedSignals {
            let finalSig = persistedByFP[arrival.fingerprint] ?? arrival
            newlyArrivedSignalIds.insert(finalSig.id)
            await notificationInbox.dispatchArrivalFeedback(for: finalSig, settings: settings.payload, isBackground: isBackground)
        }

        let neededKeys = await calibrationStore.collectOpenTimeframeKeys(store: store, journalEntries: journalCoordinator.allEntries, excludingPrimaryTF: entryTF)
        var candlesByTF = await scanEngine.fetchCandlesForSecondaryTimeframes(
            neededKeys: neededKeys, primaryEntryTF: entryTF, primaryHTFTF: htfTF,
            primaryClosedBySymbol: result.sanitizedClosedBySymbol, primaryHTFBySymbol: result.sanitizedHTFBySymbol,
            cryptoPrimary: settings.payload.cryptoPrimaryExchange, tradFiPref: settings.payload.tradFiProviderPreference,
            serverNow: result.serverNowEpochSeconds, cache: marketDataCache, onLog: logHook
        )
        candlesByTF[entryTF] = result.sanitizedClosedBySymbol

        await calibrationStore.evaluatePersistedOutcomesAsync(store: store, candlesByTimeframe: candlesByTF)

        let postScanNow = Date().timeIntervalSince1970
        let livePriceMap = currentLivePricesMap()
        let capturedCount = journalCoordinator.captureFromScan(
            signals: persistedSignals, traps: result.activeTraps, candlesBySymbol: result.sanitizedClosedBySymbol,
            livePrices: livePriceMap, timeframe: entryTF, activeProfileKey: settings.activeStrategyProfile.profileKey,
            regimeBySymbol: result.regimeBySymbol, providerBySymbol: result.providerBySymbol,
            calendarEvents: calendarEvents, breakingNews: breakingNews, now: postScanNow
        )
        for (tf, barsMap) in candlesByTF {
            await journalCoordinator.reconcileClosedCandles(candlesBySymbol: barsMap, candlesTimeframe: tf, livePrices: livePriceMap, now: postScanNow)
        }
        guard !Task.isCancelled, generation == scanGeneration else { return false }

        let trapInputs = ScanExecutionEngine.buildTrapLogUpsertInputs(trapRecords: result.trapRecords, journalEntries: journalCoordinator.allEntries)
        if !trapInputs.isEmpty { _ = await store.upsertTrapLogsAsync(trapInputs) }
        if capturedCount > 0 { diagnosticLog.log(.info, category: .engine, message: "Auto-journal captured \(capturedCount) new setup(s).") }

        self.activeTraps = result.activeTraps
        applyDashboardSnapshot(await store.loadDashboardSnapshotAsync())
        await refreshMTFSnapshotsAsync()
        if !isBackground {
            prefetchVisibleSignalEvidence(for: displaySignals)
        }

        let completedCleanly = result.completedCleanly(requestedAssetCount: enabledAssets.count)
        if completedCleanly { backgroundScheduler.recordCleanScanCompletion(at: Date()) }
        let elapsed = Date().timeIntervalSince(scanStart)
        diagnosticLog.log(result.errors.isEmpty ? .info : .warn, category: isBackground ? .background : .engine,
                          message: "Scan finished in \(String(format: "%.1fs", elapsed)) · \(persistedSignals.count) setups, \(result.activeTraps.count) traps, \(result.errors.count) errors.")
        if !result.errors.isEmpty { self.lastScanError = result.errors.prefix(2).joined(separator: " • ") }
        return completedCleanly
    }

    public func scanOnOpenIfDue(nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) {
        backgroundScheduler.scanOnOpenIfDue(settings: settings.payload, isScanning: isScanning, nowEpochSeconds: nowEpochSeconds) { [weak self] in
            self?.startScan(isBackground: false, forceRestart: true)
        }
    }

    public func restartAutoScanLoop() {
        backgroundScheduler.restartAutoScanLoop(
            configuredMinutes: { [weak self] in self?.settings.payload.autoScanIntervalMinutes ?? 0 },
            isScanning: { [weak self] in self?.isScanning ?? true },
            onRunScan: { [weak self] in
                guard let self, let reserved = self.reserveScanGeneration(forceRestart: false) else { return }
                let task: Task<Void, Never> = Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.runScanAndReportSuccess(isBackground: false, reservedGeneration: reserved)
                }
                self.activeScanTask = task
                await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            }
        )
    }

    public func stopAutoScanLoop() { backgroundScheduler.stopAutoScanLoop() }

    public func registerBackgroundTask() {
        backgroundScheduler.registerBackgroundTask(
            onRunBackgroundScan: { [weak self] in
                guard let self, let reserved = self.reserveScanGeneration(forceRestart: true) else { return false }
                let bgTask: Task<Bool, Never> = Task { @MainActor [weak self] in
                    guard let self else { return false }
                    return await self.runScanAndReportSuccess(isBackground: true, reservedGeneration: reserved)
                }
                self.activeScanTask = Task {
                    await withTaskCancellationHandler {
                        _ = await bgTask.value
                    } onCancel: {
                        bgTask.cancel()
                    }
                }
                return await withTaskCancellationHandler { await bgTask.value } onCancel: { bgTask.cancel() }
            },
            onScheduleNext: { [weak self] in self?.scheduleNextBackgroundRefresh() }
        )
    }

    public func scheduleNextBackgroundRefresh() {
        backgroundScheduler.scheduleNextBackgroundRefresh(settings: settings.payload) { [weak self] errMsg in
            self?.diagnosticLog.log(.warn, category: .background, message: errMsg)
        }
    }

    internal func evaluatePersistedOutcomes(sanitizedClosedBySymbol: [String: [Candle]], entryTimeframe: Timeframe) {
        calibrationStore.evaluatePersistedOutcomesSync(store: store, sanitizedClosedBySymbol: sanitizedClosedBySymbol, entryTimeframe: entryTimeframe)
    }

    // MARK: - Profile Re-Evaluation, Correlations & Soft-Dismiss

    public func reevaluateCachedSignalsForActiveStrategyProfile() {
        liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)
        recomputeCalibration()

        reevaluationTask?.cancel()
        reevaluationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }

            let entryTF = self.settings.payload.entryTimeframe
            let htfTF = AppSettingsStore.effectiveHTFTimeframe(for: entryTF, configured: self.settings.payload.htfTimeframe)
            let engineConfig = self.settings.buildEngineConfig(reliabilityWeights: self.calibrationStore.currentReliabilityWeights())
            var fallbackEntry = self.cachedClosedCandlesBySymbol
            var fallbackProv: [String: String] = [:]
            for sig in self.signals where sig.timeframe == entryTF {
                if fallbackEntry[sig.symbol] == nil && !sig.recentCandles.isEmpty { fallbackEntry[sig.symbol] = sig.recentCandles }
                if fallbackProv[sig.symbol] == nil { fallbackProv[sig.symbol] = sig.dataProvider }
            }

            let evalResult = await self.scanEngine.reevaluateCachedAssets(
                activeAssets: self.settings.activeWatchlistAssets, entryTF: entryTF, htfTF: htfTF,
                orderFlowOn: self.settings.payload.isOrderFlowEnabled, engineConfig: engineConfig,
                calendarEvents: self.calendarEvents, breakingNews: self.breakingNews, fearGreed: self.fearGreed,
                fallbackEntryBySymbol: fallbackEntry, fallbackProviderBySymbol: fallbackProv,
                cache: self.marketDataCache, macroNews: self.macroNewsCoordinator
            )
            guard !Task.isCancelled, !evalResult.evaluatedSymbols.isEmpty else { return }

            let existingGenByFP = Dictionary(self.signals.compactMap { $0.generatedAtEpochSeconds.isFinite && $0.generatedAtEpochSeconds > 0 ? ($0.fingerprint, $0.generatedAtEpochSeconds) : nil }, uniquingKeysWith: { first, _ in first })
            let prepared: [TradeSignal] = evalResult.signals.map { sig in
                var s = sig
                if self.calibrationStore.confidenceCalibrator.isActive,
                   let p = self.calibrationStore.confidenceCalibrator.calibratedProbability(forRawScore: sig.confidencePercent) {
                    s = s.withCalibratedProbability(p, sampleCount: self.calibrationStore.confidenceCalibrator.sampleCount)
                }
                if let orig = existingGenByFP[s.fingerprint] { s = s.withGeneratedAt(orig) }
                return s
            }

            let activeFPs = Set(prepared.map(\.fingerprint))
            let staleFPs = Set(self.signals.filter { $0.timeframe == entryTF && evalResult.evaluatedSymbols.contains($0.symbol) && !activeFPs.contains($0.fingerprint) }.map(\.fingerprint))
            if !staleFPs.isEmpty { _ = await self.store.dismissSignalsAsync(fingerprints: staleFPs) }
            let toPersist = prepared.filter { !self.dismissedSignalFingerprints.contains($0.fingerprint) }
            let persisted = toPersist.isEmpty ? [] : await self.store.upsertSignalsAsync(toPersist, unDismiss: true)
            let bySymbol = Dictionary(persisted.map { ($0.symbol, $0) }, uniquingKeysWith: { _, latest in latest })

            var merged = self.signals.filter { !($0.timeframe == entryTF && evalResult.evaluatedSymbols.contains($0.symbol)) }
            merged.insert(contentsOf: bySymbol.values, at: 0)
            self.signals = merged.sorted { $0.generatedAtEpochSeconds > $1.generatedAtEpochSeconds }
            self.recomputeCorrelations()
            self.diagnosticLog.log(.info, category: .engine, message: "Re-evaluated \(evalResult.evaluatedSymbols.count) cached pair(s) (\(bySymbol.count) active) for strategy profile \(self.settings.activeStrategyProfile.profileKey).")
        }
    }

    public func recomputeCorrelations() {
        let useClusterCap = settings.payload.oneSignalPerCorrelatedCluster
        let activeList = useClusterCap ? CorrelationAnalyzer.filterOnePerCorrelatedCluster(signals: signals, candlesBySymbol: cachedClosedCandlesBySymbol) : signals
        self.cachedDisplaySignals = activeList
        self.cachedDisplaySignalsUsedClusterCap = useClusterCap
        self.cachedDisplaySignalsVersion = self.signalsMutationVersion
        self.correlationWarningsByFingerprint = CorrelationAnalyzer.analyzeActiveSignals(signals: activeList, candlesBySymbol: cachedClosedCandlesBySymbol)
        self.netExposureSummary = CorrelationAnalyzer.netExposureSummary(signals: activeList)
    }

    public var displaySignals: [TradeSignal] {
        let useClusterCap = settings.payload.oneSignalPerCorrelatedCluster
        if useClusterCap == cachedDisplaySignalsUsedClusterCap && cachedDisplaySignalsVersion == signalsMutationVersion && (useClusterCap || cachedDisplaySignals.count == signals.count) {
            return cachedDisplaySignals
        }
        return useClusterCap ? CorrelationAnalyzer.filterOnePerCorrelatedCluster(signals: signals, candlesBySymbol: cachedClosedCandlesBySymbol) : signals
    }

    public func cachedCandles(for symbol: String) -> [Candle] { cachedClosedCandlesBySymbol[symbol] ?? [] }

    public func cachedCandlesSnapshot() -> [String: [Candle]] { cachedClosedCandlesBySymbol }

    public func lastKnownPrice(for symbol: String) -> Double? {
        if let bar = cachedClosedCandlesBySymbol[symbol]?.last { return bar.close }
        return signals.first(where: { $0.symbol == symbol }).flatMap { $0.recentCandles.last?.close ?? $0.levels?.entryMid }
    }

    // MARK: - MTF Alignment Snapshots, Strategy Evidence LRU & Open-Position Watchdog

    public func mtfSnapshot(for symbol: String, referenceDirection: TradeDirection? = nil) -> MTFConfluenceSnapshot? {
        if let cached = mtfSnapshotsBySymbol[symbol] {
            guard let reqDir = referenceDirection, reqDir != cached.referenceDirection else {
                return cached
            }
            return Self.projectMTFSnapshot(cached, forReferenceDirection: reqDir)
        }
        guard let asset = WatchlistDefaults.descriptor(for: symbol) else { return nil }
        let entryTF = settings.payload.entryTimeframe
        var byTF: [Timeframe: [Candle]] = [:]
        if let bars = cachedClosedCandlesBySymbol[symbol], !bars.isEmpty {
            byTF[entryTF] = bars
        } else if let sig = signals.first(where: { $0.symbol == symbol && !$0.recentCandles.isEmpty }) {
            byTF[sig.timeframe] = sig.recentCandles
        }
        guard !byTF.isEmpty else { return nil }
        return MTFConfluenceAnalyzer.analyze(
            symbol: asset.symbol,
            marketClass: asset.marketClass,
            isCashEquityETF: asset.isCashEquityETF,
            candlesByTimeframe: byTF,
            referenceDirection: referenceDirection ?? .neutral
        )
    }

    private nonisolated static func projectMTFSnapshot(
        _ base: MTFConfluenceSnapshot,
        forReferenceDirection referenceDirection: TradeDirection
    ) -> MTFConfluenceSnapshot {
        let available = base.timeframes.filter(\.isAvailable)
        let totalWeight = available.reduce(0.0) { $0 + MTFConfluenceAnalyzer.weight(for: $1.timeframe) }
        let targetDir = (referenceDirection != .neutral) ? referenceDirection : base.consensusDirection
        let alignedCount: Int
        let opposingCount: Int
        let score: Double
        if targetDir == .neutral || available.isEmpty || totalWeight <= 1e-12 {
            alignedCount = 0
            opposingCount = 0
            score = 0.0
        } else {
            alignedCount = available.filter { $0.direction == targetDir }.count
            opposingCount = available.filter { $0.direction == targetDir.opposite }.count
            let alignedWeight = available
                .filter { $0.direction == targetDir }
                .reduce(0.0) { $0 + MTFConfluenceAnalyzer.weight(for: $1.timeframe) }
            score = min(100.0, max(0.0, (alignedWeight / totalWeight) * 100.0))
        }
        let summaryText: String
        if available.isEmpty {
            summaryText = base.summaryText
        } else if targetDir == .neutral {
            summaryText = "MTF mixed (\(available.count)/\(base.timeframes.count) TFs active · no directional consensus)"
        } else {
            let suffix = base.usedHTFFallback ? " · HTF Fallback" : ""
            summaryText = "\(alignedCount)/\(available.count) TFs aligned \(targetDir.rawValue.uppercased()) (\(Int(score.rounded()))/100)\(suffix)"
        }
        return MTFConfluenceSnapshot(
            symbol: base.symbol,
            referenceDirection: referenceDirection,
            timeframes: base.timeframes,
            alignedCount: alignedCount,
            opposingCount: opposingCount,
            availableCount: base.availableCount,
            alignmentScore: score,
            consensusDirection: base.consensusDirection,
            usedHTFFallback: base.usedHTFFallback,
            summaryText: summaryText
        )
    }

    private func scheduleMTFRefresh() {
        mtfRefreshTask?.cancel()
        mtfRefreshTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.refreshMTFSnapshotsAsync()
        }
    }

    internal func refreshMTFSnapshotsAsync() async {
        let allByTF = await marketDataCache.allCandlesByTimeframe()
        guard !Task.isCancelled else { return }
        let entryTF = settings.payload.entryTimeframe
        var bySymbol: [String: [Timeframe: [Candle]]] = [:]
        for (tf, map) in allByTF {
            for (sym, bars) in map where !bars.isEmpty {
                bySymbol[sym, default: [:]][tf] = bars
            }
        }
        for (sym, bars) in cachedClosedCandlesBySymbol where !bars.isEmpty {
            bySymbol[sym, default: [:]][entryTF] = bars
        }
        for sig in signals where !sig.recentCandles.isEmpty {
            if bySymbol[sig.symbol]?[sig.timeframe] == nil {
                bySymbol[sig.symbol, default: [:]][sig.timeframe] = sig.recentCandles
            }
        }
        guard !bySymbol.isEmpty else { return }

        let dirBySymbol = Dictionary(
            signals.map { ($0.symbol, $0.direction) },
            uniquingKeysWith: { first, _ in first }
        )
        let inputBySymbol = bySymbol
        let computed: [String: MTFConfluenceSnapshot] = await Task.detached(priority: .utility) {
            var out: [String: MTFConfluenceSnapshot] = [:]
            out.reserveCapacity(inputBySymbol.count)
            for (sym, tfMap) in inputBySymbol {
                if Task.isCancelled { break }
                guard let asset = WatchlistDefaults.descriptor(for: sym) else { continue }
                let refDir = dirBySymbol[sym] ?? .neutral
                out[sym] = MTFConfluenceAnalyzer.analyze(
                    symbol: asset.symbol,
                    marketClass: asset.marketClass,
                    isCashEquityETF: asset.isCashEquityETF,
                    candlesByTimeframe: tfMap,
                    referenceDirection: refDir
                )
            }
            return out
        }.value
        guard !Task.isCancelled else { return }
        self.mtfSnapshotsBySymbol = computed
    }

    public func cachedOrBuildStrategyEvidence(
        chip: StrategyChipItem,
        signal: TradeSignal,
        chartCandles: [Candle],
        chartTimeframe: Timeframe
    ) async -> StrategyChartEvidence? {
        await marketDataCache.strategyEvidence(
            chip: chip,
            signal: signal,
            chartCandles: chartCandles,
            chartTimeframe: chartTimeframe
        )
    }

    public func prefetchVisibleSignalEvidence(for signals: [TradeSignal]) {
        guard !signals.isEmpty else { return }
        evidencePrefetchTask?.cancel()
        let cache = self.marketDataCache
        evidencePrefetchTask = Task(priority: .utility) {
            await cache.prefetchStrategyEvidence(for: signals, maxSignals: 6)
        }
    }

    @discardableResult
    public func reconcileOpenPositionsWatchdog(forceFetch: Bool = false) async -> Int {
        guard scanEngine.isOnline, !Task.isCancelled else { return 0 }
        let neededKeys = await calibrationStore.collectAllOpenTimeframeKeys(
            store: store,
            journalEntries: journalCoordinator.allEntries
        )
        guard !neededKeys.isEmpty, !Task.isCancelled else { return 0 }

        let entryTF = settings.payload.entryTimeframe
        let htfTF = AppSettingsStore.effectiveHTFTimeframe(for: entryTF, configured: settings.payload.htfTimeframe)
        let htfCached = await marketDataCache.candlesBySymbol(for: htfTF)
        let skew = await scanEngine.estimatedClockSkewSeconds()
        let serverNow = Date().timeIntervalSince1970 + (skew.isFinite ? skew : 0.0)

        let candlesByTF = await scanEngine.fetchCandlesForSecondaryTimeframes(
            neededKeys: neededKeys,
            primaryEntryTF: entryTF,
            primaryHTFTF: htfTF,
            primaryClosedBySymbol: cachedClosedCandlesBySymbol,
            primaryHTFBySymbol: htfCached,
            cryptoPrimary: settings.payload.cryptoPrimaryExchange,
            tradFiPref: settings.payload.tradFiProviderPreference,
            serverNow: serverNow,
            cache: marketDataCache,
            onLog: makeProviderLogHook(prefix: "[Watchdog] "),
            includePrimaryTimeframe: true,
            forceFetch: forceFetch
        )
        guard !candlesByTF.isEmpty, !Task.isCancelled else { return 0 }

        await calibrationStore.evaluatePersistedOutcomesAsync(store: store, candlesByTimeframe: candlesByTF)
        let liveMap = currentLivePricesMap()
        let nowEpoch = Date().timeIntervalSince1970
        var reconciledPairs = 0
        for (tf, barsMap) in candlesByTF where !barsMap.isEmpty {
            reconciledPairs += barsMap.count
            await journalCoordinator.reconcileClosedCandles(
                candlesBySymbol: barsMap,
                candlesTimeframe: tf,
                livePrices: liveMap,
                now: nowEpoch
            )
        }
        if reconciledPairs > 0 {
            applyDashboardSnapshot(await store.loadDashboardSnapshotAsync())
            await refreshMTFSnapshotsAsync()
        }
        return reconciledPairs
    }

    private func restartMTFWatchdogLoopIfNeeded() {
        mtfWatchdogTask?.cancel()
        guard isSceneForegroundActive else { return }
        mtfWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(90))
                guard let self, !Task.isCancelled, self.isSceneForegroundActive else { return }
                if !self.isScanning && !self.journalCoordinator.openTrackedSymbols.isEmpty {
                    _ = await self.reconcileOpenPositionsWatchdog(forceFetch: false)
                }
            }
        }
    }

    public func deleteSignal(fingerprint: String) {
        dismissedSignalFingerprints.insert(fingerprint); store.dismissSignal(fingerprint: fingerprint)
        signals.removeAll { $0.fingerprint == fingerprint }; recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Dismissed signal card \(fingerprint) (Calibration Stats preserved).")
    }

    public func deleteSignals(fingerprints: Set<String>) {
        guard !fingerprints.isEmpty else { return }
        dismissedSignalFingerprints.formUnion(fingerprints); store.dismissSignals(fingerprints: fingerprints)
        signals.removeAll { fingerprints.contains($0.fingerprint) }; recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Dismissed \(fingerprints.count) selected signal card(s) (Calibration Stats preserved).")
    }

    public func deleteSignals(in category: SignalCategory) {
        let matching = Set(signals.filter { $0.category == category }.map(\.fingerprint))
        dismissedSignalFingerprints.formUnion(matching); store.dismissSignals(category: category)
        signals.removeAll { $0.category == category }; recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Cleared \(category.rawValue) tab (\(matching.count) cards; Calibration Stats preserved).")
    }

    public func deleteAllSignals() {
        dismissedSignalFingerprints.formUnion(signals.map(\.fingerprint)); store.dismissAllSignals()
        signals = []; recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Cleared all signal cards from Signals feed (Calibration Stats preserved).")
    }

    // MARK: - Calibration, Macro/News, AI & Notifications Forwarding

    public func recomputeCalibration() {
        calibrationStore.recompute(
            signalsByFingerprint: store.fetchSignalsByFingerprint(limit: 0, includeDismissed: true),
            trackedEntries: journalCoordinator.allEntries,
            filter: settings.buildCalibrationFilterConfig(),
            activeProfile: settings.activeStrategyProfile,
            entryTimeframe: settings.payload.entryTimeframe
        )
    }

    public func strategyBreakdown(forStrategyId strategyId: String, filter: CalibrationFilterConfig) -> StrategyDiagnosticBreakdown? {
        calibrationStore.strategyBreakdown(forStrategyId: strategyId, filter: filter)
    }

    public func trades(forStrategyId strategyId: String, filter: CalibrationFilterConfig? = nil) -> [StrategyTradeItem] {
        calibrationStore.trades(
            forStrategyId: strategyId, filter: filter,
            signalsByFingerprint: store.fetchSignalsByFingerprint(limit: 0, includeDismissed: true),
            trackedEntries: journalCoordinator.allEntries
        )
    }

    public var imminentPreNewsEvent: PreNewsShieldStatus? {
        MacroNewsCoordinator.imminentPreNewsEvent(for: settings.activeWatchlistAssets, events: calendarEvents)
    }

    private func applyMacroRefreshResult(
        _ result: MacroNewsRefreshResult,
        isBackground: Bool,
        rescheduleReleaseBooster: Bool = true
    ) async {
        if let events = result.calendarEvents {
            self.calendarEvents = events
            if let source = result.calendarSourceLabel { self.calendarSourceLabel = source }
            if let clusters = result.calendarClusters { self.calendarClusters = clusters }
            if let healthy = result.calendarHealthy, let ms = result.calendarLatencyMs {
                self.feedHealthResults = await scanEngine.recordExternalFeedHealth(
                    key: "calendar", displayName: "Economic Calendar (\(result.calendarSourceLabel ?? "Calendar"))",
                    success: healthy, latencyMs: ms, detail: "\(events.count) events", errorText: healthy ? nil : "No events returned"
                )
            }
            await notificationInbox.reschedulePreNewsCountdownsNow(events: events, settings: settings.payload, nowEpochSeconds: result.refreshedAt.timeIntervalSince1970)
            await notificationInbox.recordMacroAndPreNewsNotifications(clusters: result.calendarClusters ?? [], imminentShield: imminentPreNewsEvent, settings: settings.payload, isBackground: isBackground, now: result.refreshedAt)
            if rescheduleReleaseBooster && !isBackground {
                scheduleReleaseActualsPollingIfNeeded()
            }
        }
        if let items = result.breakingNews {
            self.breakingNews = items; self.fearGreed = result.fearGreed
            if let healthy = result.newsHealthy, let ms = result.newsLatencyMs {
                self.feedHealthResults = await scanEngine.recordExternalFeedHealth(
                    key: "news", displayName: "Breaking News & Sentiment",
                    success: healthy, latencyMs: ms, detail: "\(items.count) headlines", errorText: healthy ? nil : "No headlines returned"
                )
            }
        }
    }

    private func scheduleReleaseActualsPollingIfNeeded() {
        releaseActualsPollTask?.cancel()
        releaseActualsPollTask = nil
        guard isSceneForegroundActive,
              settings.payload.economicCalendarEnabled,
              !calendarEvents.isEmpty
        else {
            isReleasePollingBoostActive = false
            return
        }

        // Fast-path: avoid spawning a foreground polling task if no biquote event lies in [-60m, +10m].
        // Never flip isReleasePollingBoostActive = true before checking exhaustedClusterKeys() inside the task.
        guard let initialWindow = MacroNewsCoordinator.nextReleasePollWindow(
            events: calendarEvents,
            nowEpochSeconds: Date().timeIntervalSince1970,
            minimumImportance: .high
        ) else {
            isReleasePollingBoostActive = false
            return
        }
        if !initialWindow.isActiveReleaseBoost {
            isReleasePollingBoostActive = false
        }

        releaseActualsPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard self.isSceneForegroundActive, self.settings.payload.economicCalendarEnabled else {
                    self.isReleasePollingBoostActive = false
                    return
                }
                let excluded = await self.macroNewsCoordinator.exhaustedClusterKeys()
                guard !Task.isCancelled else { return }
                guard self.isSceneForegroundActive, self.settings.payload.economicCalendarEnabled else {
                    self.isReleasePollingBoostActive = false
                    return
                }

                let nowEpoch = Date().timeIntervalSince1970
                guard let window = MacroNewsCoordinator.nextReleasePollWindow(
                    events: self.calendarEvents,
                    nowEpochSeconds: nowEpoch,
                    minimumImportance: .high,
                    excludingClusterKeys: excluded
                ) else {
                    self.isReleasePollingBoostActive = false
                    return
                }

                self.isReleasePollingBoostActive = window.isActiveReleaseBoost
                if window.isActiveReleaseBoost {
                    let polled = await self.macroNewsCoordinator.pollForReleaseActualsIfDue(
                        currentEvents: self.calendarEvents,
                        nowEpochSeconds: nowEpoch,
                        minimumImportance: .high
                    )
                    guard !Task.isCancelled else { return }
                    let didPoll: Bool
                    if let polled {
                        didPoll = true
                        await self.applyMacroRefreshResult(
                            polled.result,
                            isBackground: false,
                            rescheduleReleaseBooster: false
                        )
                        guard !Task.isCancelled else { return }
                        if polled.didPublishNewActual {
                            self.diagnosticLog.log(
                                .info,
                                category: .feed,
                                message: "biquote.io release booster captured published actual(s) for \(polled.window.targetEvent.name)."
                            )
                        }
                    } else {
                        didPoll = false
                    }

                    guard self.isSceneForegroundActive, self.settings.payload.economicCalendarEnabled else {
                        self.isReleasePollingBoostActive = false
                        return
                    }
                    let nextExcluded = await self.macroNewsCoordinator.exhaustedClusterKeys()
                    guard !Task.isCancelled else { return }
                    guard self.isSceneForegroundActive, self.settings.payload.economicCalendarEnabled else {
                        self.isReleasePollingBoostActive = false
                        return
                    }
                    let postNow = Date().timeIntervalSince1970
                    guard let nextWindow = MacroNewsCoordinator.nextReleasePollWindow(
                        events: self.calendarEvents,
                        nowEpochSeconds: postNow,
                        minimumImportance: .high,
                        excludingClusterKeys: nextExcluded
                    ) else {
                        self.isReleasePollingBoostActive = false
                        return
                    }
                    self.isReleasePollingBoostActive = nextWindow.isActiveReleaseBoost
                    let sleepDelay: TimeInterval
                    if !didPoll && nextWindow.isActiveReleaseBoost && nextWindow.clusterKey == window.clusterKey {
                        sleepDelay = max(5.0, nextWindow.nextPollDelaySeconds)
                    } else {
                        sleepDelay = max(1.0, nextWindow.nextPollDelaySeconds)
                    }
                    try? await Task.sleep(for: .seconds(sleepDelay))
                    guard !Task.isCancelled else { return }
                } else {
                    try? await Task.sleep(for: .seconds(max(1.0, window.nextPollDelaySeconds)))
                    guard !Task.isCancelled else { return }
                }
            }
        }
    }

    public func evaluateNewsTrade(summary: NewsMarketSummary, symbol: String) async -> NewsTradeEvaluation {
        guard let asset = WatchlistDefaults.descriptor(for: symbol) else {
            return NewsTradeEvaluation(symbol: symbol, newsBias: summary.headlineBias, verdict: .waitNoTrade, signal: nil,
                                       headlineSummary: "Symbol \(symbol) is not configured in Confluence watchlist.",
                                       alignmentNotes: [], requiredConfirmations: ["Select a supported watchlist asset."])
        }
        let entryTF = settings.payload.entryTimeframe
        let htfTF = AppSettingsStore.effectiveHTFTimeframe(for: entryTF, configured: settings.payload.htfTimeframe)
        let config = settings.buildEngineConfig(reliabilityWeights: calibrationStore.currentReliabilityWeights())
        let fallbackSig = signals.first { $0.symbol == asset.symbol && $0.timeframe == entryTF && !$0.recentCandles.isEmpty }

        let result = await macroNewsCoordinator.evaluateNewsTrade(
            summary: summary, asset: asset, entryTF: entryTF, htfTF: htfTF,
            cryptoPrimary: settings.payload.cryptoPrimaryExchange, tradFiPref: settings.payload.tradFiProviderPreference,
            positioningOn: settings.payload.positioningFeedsEnabled, engineConfig: config,
            calendarEvents: calendarEvents, breakingNews: breakingNews, fearGreed: fearGreed,
            fallbackCandlesMatchingEntryTF: fallbackSig?.recentCandles ?? [], fallbackProviderName: fallbackSig?.dataProvider, cache: marketDataCache
        )
        if let warn = result.diagnosticWarning { diagnosticLog.log(.warn, category: .feed, message: warn) }

        let eval = result.evaluation
        if eval.verdict == .actionableSetup, let sig = eval.signal, sig.levels != nil {
            let newsSignal = await store.upsertSignalAsync(sig.withOrigin(.news), unDismiss: true)
            dismissedSignalFingerprints.remove(newsSignal.fingerprint)
            var updated = signals.filter { $0.fingerprint != newsSignal.fingerprint }
            updated.insert(newsSignal, at: 0)
            self.signals = updated.sorted { $0.generatedAtEpochSeconds > $1.generatedAtEpochSeconds }
            recomputeCorrelations()
            _ = journalCoordinator.captureFromScan(
                signals: [newsSignal], traps: [], candlesBySymbol: [asset.symbol: result.sanitizedEntryCandles],
                livePrices: currentLivePricesMap(), timeframe: entryTF, activeProfileKey: settings.activeStrategyProfile.profileKey,
                regimeBySymbol: result.regime.map { [asset.symbol: $0] } ?? [:], providerBySymbol: [asset.symbol: result.providerName],
                calendarEvents: calendarEvents, breakingNews: breakingNews
            )
            return NewsTradeEvaluation(symbol: eval.symbol, newsBias: eval.newsBias, verdict: eval.verdict, signal: newsSignal,
                                       headlineSummary: eval.headlineSummary, alignmentNotes: eval.alignmentNotes, requiredConfirmations: eval.requiredConfirmations)
        }
        return eval
    }

    public func availableModels(for provider: AIProviderOption) -> [AIModelInfo] {
        if let fetched = discoveredAIModels[provider], !fetched.isEmpty { return fetched }
        return provider.fallbackModels
    }

    public func testSelectedAIProviderKey() async {
        let provider = settings.payload.aiProvider
        isTestingAIKey = true; aiKeyTestMessage = nil
        defer { isTestingAIKey = false }
        guard let key = await KeychainStore.shared.read(provider.keychainKey), !key.isEmpty else {
            aiKeyTestMessage = "Save a \(provider.shortLabel) API key first."; return
        }
        do {
            let models = try await scanEngine.testAIProviderKey(provider: provider, apiKey: key)
            discoveredAIModels[provider] = models
            if let first = models.first, !models.contains(where: { $0.id == settings.payload.aiModelID }) { settings.payload.aiModelID = first.id }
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
            let summary = try await macroNewsCoordinator.summarizeBreakingNewsImpact(
                headline: headline, affectedAssets: affectedAssets, provider: provider, apiKey: key,
                dailyLimit: settings.payload.geminiDailyCallLimit, modelID: settings.payload.aiModelID
            )
            self.geminiDailyCallsUsed = AIDailyUsageTracker.currentCount()
            return summary
        } catch {
            diagnosticLog.log(.warn, category: .ai, message: "AI news summary (\(provider.shortLabel)) failed: \(error.localizedDescription)")
            return nil
        }
    }

    public func reloadNotifications() { notificationInbox.reloadNotifications() }
    @discardableResult
    public func recordNotification(_ item: NotificationItemSnapshot) -> Bool { notificationInbox.recordNotification(item) }
    public func markNotificationRead(id: String, read: Bool = true) { notificationInbox.markNotificationRead(id: id, read: read) }
    public func markAllNotificationsRead() { notificationInbox.markAllNotificationsRead() }
    public func deleteNotification(id: String) { notificationInbox.deleteNotification(id: id) }
    public func clearAllNotifications() { notificationInbox.clearAllNotifications() }
    public func handleNotificationTap(_ item: NotificationItemSnapshot) { notificationInbox.handleNotificationTap(item) }
    public func refreshNotificationStatus() async { await notificationInbox.refreshNotificationStatus() }
    public func requestNotifications() async { await notificationInbox.requestNotifications() }
    public func reschedulePreNewsCountdownsNow() async { await notificationInbox.reschedulePreNewsCountdownsNow(events: calendarEvents, settings: settings.payload) }
    public func markQuietHoursDigestRead() { notificationInbox.markQuietHoursDigestRead() }
    public func dismissQuietHoursDigest() { notificationInbox.dismissQuietHoursDigest() }

    // MARK: - Charts, Replay, Health, Diagnostics & Exports

    public func fetchChartCandles(symbol: String, timeframe: Timeframe, limit: Int = 500, endTimeEpochSeconds: TimeInterval? = nil) async throws -> OHLCVFetchResult {
        let fetched = try await marketDataCache.fetchChartCandles(
            symbol: symbol, timeframe: timeframe, limit: limit, endTimeEpochSeconds: endTimeEpochSeconds,
            cryptoPrimary: settings.payload.cryptoPrimaryExchange, tradFiPref: settings.payload.tradFiProviderPreference,
            onLog: makeProviderLogHook(prefix: "[Chart] ")
        )
        let res = fetched.result
        if endTimeEpochSeconds == nil {
            if let latestClose = res.candles.last?.close {
                livePriceService.seedReferenceClose(latestClose, for: symbol)
            }
            scheduleMTFRefresh()
        }
        feedHealthResults = await scanEngine.recordExternalFeedHealth(
            key: "ohlcv_\(res.providerName)", displayName: "OHLCV · \(res.providerName)",
            success: true, didFallback: res.didFallback, latencyMs: res.latencyMs,
            detail: "Chart \(symbol) \(timeframe.displayLabel) · \(res.candles.count) closed bars",
            droppedFormingBars: fetched.droppedFormingBars, closedBarCount: res.candles.count, lastBarEpochSeconds: res.candles.last?.closeTimeEpochSeconds
        )
        diagnosticLog.log(.info, category: .feed, message: "Chart loaded \(symbol) \(timeframe.displayLabel) via \(res.providerName) (\(res.candles.count) closed bars).")
        return res
    }

    public func loadTradeReplayContext(for trade: StrategyTradeItem) async -> TradeReplayContext {
        let cached = await store.fetchReplayCandlesAsync(fingerprint: trade.fingerprint)
        let loaded = await marketDataCache.loadTradeReplayContext(
            for: trade, cachedReplay: cached, cryptoPrimary: settings.payload.cryptoPrimaryExchange,
            tradFiPref: settings.payload.tradFiProviderPreference, onLog: makeProviderLogHook(prefix: "[Replay] ")
        )
        if let candles = loaded.candlesToPersist, !candles.isEmpty, let provider = loaded.providerToPersist {
            _ = await store.saveReplayCandlesAsync(ReplayCandleSaveInput(fingerprint: trade.fingerprint, symbol: trade.symbol, timeframe: trade.timeframe, providerName: provider, candles: candles))
        }
        return loaded.context
    }

    public func refreshCOTManually() async { await scanEngine.refreshCOTManually() }

    public func runFeedHealthCheck() async {
        guard !isCheckingHealth else { return }
        isCheckingHealth = true; defer { isCheckingHealth = false }
        feedHealthResults = await scanEngine.runFeedHealthCheck(cryptoPrimary: settings.payload.cryptoPrimaryExchange, tradFiPref: settings.payload.tradFiProviderPreference)
        diagnosticLog.log(.info, category: .feed, message: "Feed health check completed: \(feedHealthResults.filter(\.healthy).count)/\(feedHealthResults.count) healthy.")
    }

    @discardableResult
    public func captureDiagnosticsHealthSnapshot() async -> RuntimeDiagnosticsHealthSnapshot {
        async let persistenceTask = store.persistenceHealthSnapshot()
        async let livePriceTask = livePriceService.telemetrySnapshot()
        async let budgetTask = scanEngine.currentConcurrencyBudget(isBackground: false)
        async let evidenceCountTask = marketDataCache.strategyEvidenceCacheCount()

        let (persistence, livePrice, budget, evidenceCount) = await (
            persistenceTask, livePriceTask, budgetTask, evidenceCountTask
        )
        let liveOF = liveOrderFlowService.telemetrySnapshot()
        let snapshot = RuntimeDiagnosticsHealthSnapshot(
            capturedAt: Date(),
            persistence: persistence,
            pendingDiagnosticLogs: store.pendingDiagnosticLogCount,
            livePrice: livePrice,
            liveOrderFlow: liveOF,
            networkPath: scanEngine.currentPathProfile,
            scanConcurrencyBudget: budget,
            strategyEvidenceCacheCount: evidenceCount,
            isReleasePollingBoostActive: isReleasePollingBoostActive,
            healthyFeedCount: feedHealthResults.filter(\.healthy).count,
            totalFeedCount: feedHealthResults.count
        )
        self.latestDiagnosticsHealth = snapshot
        return snapshot
    }

    public func exportBackupArchiveURL() -> URL? {
        BackupArchiveService.exportBackupFile(settings: settings.payload, store: store, appVersion: AppVersionMetadata.currentShortVersion)
    }

    public func exportBackupJSONString() -> String? {
        BackupArchiveService.exportBackupJSONString(settings: settings.payload, store: store, appVersion: AppVersionMetadata.currentShortVersion)
    }

    public func previewBackupArchive(
        from data: Data,
        mode: BackupImportMode,
        restoreSettingsInMerge: Bool = false
    ) throws -> BackupRestorePreview {
        try BackupArchiveService.previewRestore(
            from: data,
            mode: mode,
            localSettings: settings.payload,
            dataStore: store,
            restoreSettingsInMerge: restoreSettingsInMerge
        )
    }

    public func previewBackupArchiveAsync(
        from data: Data,
        mode: BackupImportMode,
        restoreSettingsInMerge: Bool = false
    ) async throws -> BackupRestorePreview {
        try await BackupArchiveService.previewRestoreAsync(
            from: data,
            mode: mode,
            localSettings: settings.payload,
            dataStore: store,
            restoreSettingsInMerge: restoreSettingsInMerge
        )
    }

    public func importBackupArchive(from data: Data, mode: BackupImportMode, restoreSettingsInMerge: Bool = false) throws -> BackupImportSummary {
        let summary = try BackupArchiveService.restoreArchive(from: data, mode: mode, settingsStore: settings, dataStore: store, restoreSettingsInMerge: restoreSettingsInMerge)
        liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)
        journalCoordinator.runLookaheadQuarantineMigrationIfNeeded(force: true)
        loadPersistedState()
        diagnosticLog.log(.info, category: .engine, message: "Restored backup (\(mode.rawValue)): \(summary.signalsImported) signals, \(summary.outcomesImported) outcomes, \(summary.journalImported) journal entries, \(summary.trapLogsImported) traps.")
        return summary
    }

    public func importBackupArchiveAsync(
        from data: Data,
        mode: BackupImportMode,
        restoreSettingsInMerge: Bool = false
    ) async throws -> BackupImportSummary {
        let summary = try await BackupArchiveService.restoreArchiveAsync(
            from: data,
            mode: mode,
            settingsStore: settings,
            dataStore: store,
            restoreSettingsInMerge: restoreSettingsInMerge
        )
        liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)
        _ = await store.runLookaheadQuarantineMigrationAsync(force: true)
        applyDashboardSnapshot(await store.loadDashboardSnapshotAsync())
        await refreshMTFSnapshotsAsync()
        diagnosticLog.log(.info, category: .engine, message: "Restored backup (\(mode.rawValue)): \(summary.signalsImported) signals, \(summary.outcomesImported) outcomes, \(summary.journalImported) journal entries, \(summary.trapLogsImported) traps.")
        return summary
    }

    public func exportTradeLedgerCSVURL() -> URL? {
        BackupArchiveService.writeCSVToTemporaryFile(content: BackupArchiveService.buildTradeLedgerCSV(entries: tradeLedger), filename: "Confluence_Trade_Ledger.csv")
    }

    public func exportJournalCSVURL() -> URL? {
        let tracked = journalCoordinator.allEntries
        // Lazy-fetch legacy manual JournalEntry rows ONLY on demand when the automatic journal is empty.
        let csv = tracked.isEmpty
            ? BackupArchiveService.buildJournalCSV(entries: store.fetchJournalEntries(limit: 500))
            : BackupArchiveService.buildTrackedJournalCSV(entries: tracked)
        return BackupArchiveService.writeCSVToTemporaryFile(content: csv, filename: "Confluence_Trade_Journal.csv")
    }

    private func makeProviderLogHook(prefix: String?) -> ProviderLogHook {
        let diag = self.diagnosticLog
        return { [weak diag] sev, cat, msg in
            Task { @MainActor [weak diag] in
                guard let diag else { return }
                diag.log(DiagnosticSeverity(rawValue: sev) ?? .info, category: DiagnosticCategory(rawValue: cat) ?? .feed, message: prefix.map { "\($0)\(msg)" } ?? msg)
            }
        }
    }
}
