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
    @ObservationIgnored private var dismissedSignalFingerprints: Set<String> = []
    @ObservationIgnored private var feedHealthMap: [String: FeedHealthEntry] = [:]
    @ObservationIgnored private var lastManualScanStartedAt: Date?
    @ObservationIgnored private var lastMacroNewsRefreshAt: Date?
    @ObservationIgnored private var macroNewsRefreshTask: Task<Void, Never>?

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
    private var cachedClosedCandlesBySymbol: [String: [Candle]] = [:] {
        didSet { signalsMutationVersion &+= 1 }
    }
    @ObservationIgnored private var cachedHTFCandlesBySymbol: [String: [Candle]] = [:]
    @ObservationIgnored private var cachedProviderBySymbol: [String: String] = [:]
    @ObservationIgnored private var cachedOrderFlowBySymbol: [String: OrderFlowSnapshot] = [:]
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
    public let scalpJournalCoordinator: SignalJournalCoordinator
    public var journalSectionStats: [JournalSectionStat] = WinRateBreakdown.byJournalSection(entries: [])
    public var originWinRates: [OriginWinRateStat] = WinRateBreakdown.byOrigin(records: [])
    public var strengthBuckets: [StrengthBucketStat] = WinRateBreakdown.byStrengthBucket(records: [])
    public var nextScheduledScanEpochSeconds: TimeInterval? = nil
    @ObservationIgnored private var autoScanTask: Task<Void, Never>?
    @ObservationIgnored private var activeScanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration: UInt64 = 0

    // Dedicated Scalping Desk state (strictly isolated from Main signals, Main Journal & Main Calibration)
    public enum ScalpHapticEvent: String, Sendable, Equatable {
        case armedPreview
        case marginRejectedExecute
        case invalidated
    }

    public var scalpSignals: [TradeSignal] = []
    public var scalpVerdicts: [NextCandleScalpVerdict] = []
    public var activeScalpVerdict: NextCandleScalpVerdict? = nil
    public var activeScalpAntiFlipGuard: ScalpAntiFlipGuard? = nil
    public var activeScalpFeedEvaluation: ScalpLiveFeedEvaluation? = nil
    public var scalpHapticEvent: ScalpHapticEvent? = nil
    public var scalpHapticToken: Int = 0
    public var isScalpFeedStale: Bool = false
    public var isScalpScanning: Bool = false
    public var scalpScanProgress: String? = nil
    public var lastScalpScanDate: Date? = nil
    public var lastScalpScanError: String? = nil
    public var scalpSectionStats: [JournalSectionStat] = WinRateBreakdown.byJournalSection(entries: [])
    public var scalpPsychologySummary: ScalpPsychologySummary = ScalpPsychologyAnalyzer.analyze(entries: [])
    public var requestedStatsSubTab: Int? = nil
    @ObservationIgnored private var cachedScalpCandlesBySymbol: [String: [Candle]] = [:]
    @ObservationIgnored private var armedPreviewDirectionBySymbol: [String: TradeDirection] = [:]
    @ObservationIgnored private var activeScalpScanTask: Task<Void, Never>?
    @ObservationIgnored private var scalpScanGeneration: UInt64 = 0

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
        self.journalCoordinator = SignalJournalCoordinator(store: store, scope: .main)
        self.scalpJournalCoordinator = SignalJournalCoordinator(store: store, scope: .scalp)
        self.liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)

        self.journalCoordinator.onStatsChanged = { [weak self] in
            guard let self else { return }
            self.recomputeCalibration()
            self.acquireActivePositionsLiveFeed()
        }
        self.journalCoordinator.onDiagnosticWarning = { [weak self] msg in
            guard let self else { return }
            self.diagnosticLog.log(.warn, category: .engine, message: msg)
        }
        self.scalpJournalCoordinator.onStatsChanged = { [weak self] in
            guard let self else { return }
            self.scalpSectionStats = self.scalpJournalCoordinator.sectionStats
            self.scalpPsychologySummary = self.scalpJournalCoordinator.scalpPsychology
            self.acquireActivePositionsLiveFeed()
        }
        self.scalpJournalCoordinator.onDiagnosticWarning = { [weak self] msg in
            guard let self else { return }
            self.diagnosticLog.log(.warn, category: .engine, message: "[Scalp] \(msg)")
        }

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

    /// Updates Main Higher-Timeframe Bias (`1H | 4H | 1D`) strictly enforcing `HTF > Entry`.
    /// Clears cached HTF candles so the engine runs its next structure/bias evaluation genuinely on the new HTF candles.
    public func handleHTFTimeframeChanged(to newHTF: Timeframe) {
        let entryTF = settings.payload.entryTimeframe
        guard Timeframe.mainHTFTimeframes.contains(newHTF),
              newHTF.seconds > entryTF.seconds,
              settings.payload.htfTimeframe != newHTF else { return }
        if isScanning {
            diagnosticLog.log(.warn, category: .engine, message: "Cancelling in-flight scan due to HTF bias switch -> \(newHTF.displayLabel).")
        }
        activeScanTask?.cancel()
        activeScanTask = nil
        scanGeneration &+= 1
        isScanning = false
        settings.payload.htfTimeframe = newHTF
        cachedHTFCandlesBySymbol.removeAll(keepingCapacity: true)
        lastManualScanStartedAt = Date()
        activeScanTask = Task { [weak self] in
            await self?.scanAllMarkets(isBackground: false)
        }
    }

    /// Updates Dedicated Scalping Desk entry timeframe (`1m | 3m | 5m`), ensuring scalp HTF stays strictly `> Entry`.
    public func handleScalpEntryTimeframeChanged(to newTF: Timeframe) {
        guard newTF.isScalpingTimeframe else { return }
        if settings.payload.scalpEntryTimeframe != newTF {
            settings.payload.scalpEntryTimeframe = newTF
        }
        let safeHTF = Timeframe.effectiveScalpHTF(for: newTF, configured: settings.payload.scalpHTFTimeframe)
        if settings.payload.scalpHTFTimeframe != safeHTF {
            settings.payload.scalpHTFTimeframe = safeHTF
        }
        cachedScalpCandlesBySymbol.removeAll(keepingCapacity: true)
    }

    /// Updates Dedicated Scalping Desk HTF Bias (`5m | 15m | 30m | 1H`), strictly preventing `HTF <= Entry`.
    public func handleScalpHTFTimeframeChanged(to newHTF: Timeframe) {
        let entryTF = settings.payload.scalpEntryTimeframe
        guard Timeframe.scalpHTFTimeframes.contains(newHTF),
              newHTF.seconds > entryTF.seconds else { return }
        settings.payload.scalpHTFTimeframe = newHTF
    }

    public func cachedScalpCandles(for symbol: String) -> [Candle] {
        cachedScalpCandlesBySymbol[symbol] ?? []
    }

    /// Runs the isolated Next-Candle Close Predictor & Safety-Margin Entry Engine (`NextCandleScalpEngine`)
    /// on `1m | 3m | 5m` using a single `1m` fetch (`limit = 500`) -> local `3m / 5m` derivation + 1 HTF fetch.
    /// Never mutates Main `signals`, Main `PersistedSignalRecord`, Main Calibration, or Main `journalCoordinator`.
    public func scanScalpMarkets(didReceiveBarCloseEvent: Bool = false) async {
        guard !isScalpScanning else { return }
        guard reachability.isOnline else {
            lastScalpScanError = "Device is offline."
            isScalpFeedStale = true
            return
        }

        let entryTF = settings.payload.scalpEntryTimeframe.isScalpingTimeframe ? settings.payload.scalpEntryTimeframe : .m1
        let htfTF = Timeframe.effectiveScalpHTF(for: entryTF, configured: settings.payload.scalpHTFTimeframe)
        if settings.payload.scalpHTFTimeframe != htfTF {
            settings.payload.scalpHTFTimeframe = htfTF
        }
        let payoffMode = settings.payload.scalpPayoffMode

        let targetAssets: [AssetDescriptor]
        switch settings.payload.scalpScanMode {
        case .singlePair:
            if let explicit = WatchlistDefaults.descriptor(for: settings.payload.scalpSelectedSymbol) {
                targetAssets = [explicit]
            } else if let firstActive = settings.activeWatchlistAssets.first {
                settings.payload.scalpSelectedSymbol = firstActive.symbol
                targetAssets = [firstActive]
            } else {
                targetAssets = []
            }
        case .allActivePairs:
            targetAssets = settings.activeWatchlistAssets
        }

        guard !targetAssets.isEmpty else {
            lastScalpScanError = "Enable at least one pair in Markets before scanning."
            return
        }

        scalpScanGeneration &+= 1
        let generation = scalpScanGeneration
        isScalpScanning = true
        lastScalpScanError = nil
        isScalpFeedStale = false
        scalpScanProgress = "Analyzing \(targetAssets.count == 1 ? targetAssets[0].symbol : "\(targetAssets.count) pairs") (\(entryTF.displayLabel))…"

        defer {
            if generation == scalpScanGeneration {
                isScalpScanning = false
                lastScalpScanDate = Date()
                scalpScanProgress = nil
            }
        }

        let cryptoPrimary = settings.payload.cryptoPrimaryExchange
        let tradFiPref = settings.payload.tradFiProviderPreference
        let orderFlowOn = settings.payload.isOrderFlowEnabled
        let calendarSnapshot = calendarEvents
        let httpClient = self.http
        let cRouter = self.cryptoRouter
        let tRouter = self.tradFiRouter
        let ofAdapter = self.orderFlowAdapter
        let dualStats = scalpJournalCoordinator.dualModeStats(for: payoffMode == .fixedExpiry ? .pureClose : .spreadAdjusted)
        let resolvedHistCount = dualStats.combinedResolved
        let resolvedHistWins = dualStats.combinedWins
        let armedPreviewMap = self.armedPreviewDirectionBySymbol
        let logHook: ProviderLogHook = { [weak self] sev, cat, msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let severity = DiagnosticSeverity(rawValue: sev) ?? .info
                let category = DiagnosticCategory(rawValue: cat) ?? .feed
                self.diagnosticLog.log(severity, category: category, message: "[Scalp] \(msg)")
            }
        }

        struct SingleScalpOutcome: Sendable {
            let asset: AssetDescriptor
            let verdict: NextCandleScalpVerdict?
            let closedEntryBars: [Candle]
            let isStale: Bool
            let errorText: String?
            let isOffline: Bool
        }

        var verdicts: [NextCandleScalpVerdict] = []
        var closedCandlesMap: [String: [Candle]] = [:]
        var errors: [String] = []
        var sawStale = false
        var nextIdx = 0

        await withTaskGroup(of: SingleScalpOutcome.self) { group in
            @MainActor func enqueueNext() {
                guard nextIdx < targetAssets.count, !Task.isCancelled, generation == scalpScanGeneration else { return }
                let asset = targetAssets[nextIdx]
                nextIdx += 1
                let armedPreviewDir = armedPreviewMap[asset.symbol]
                group.addTask(priority: .userInitiated) {
                    do {
                        // 1. Single 1m fetch (limit = 500) -> local 3m/5m derivation + 1 HTF fetch
                        let m1Result: OHLCVFetchResult
                        let htfResult: OHLCVFetchResult
                        if asset.marketClass == .crypto {
                            async let m1Task = cRouter.fetchCandles(
                                asset: asset,
                                timeframe: .m1,
                                limit: 500,
                                primary: cryptoPrimary,
                                onLog: logHook
                            )
                            async let htfTask = cRouter.fetchCandles(
                                asset: asset,
                                timeframe: htfTF,
                                limit: 120,
                                primary: cryptoPrimary,
                                onLog: logHook
                            )
                            (m1Result, htfResult) = try await (m1Task, htfTask)
                        } else {
                            async let m1Task = tRouter.fetchCandles(
                                asset: asset,
                                timeframe: .m1,
                                preference: tradFiPref,
                                limit: 500,
                                onLog: logHook
                            )
                            async let htfTask = tRouter.fetchCandles(
                                asset: asset,
                                timeframe: htfTF,
                                preference: tradFiPref,
                                limit: 120,
                                onLog: logHook
                            )
                            (m1Result, htfResult) = try await (m1Task, htfTask)
                        }

                        let skew = await httpClient.estimatedClockSkewSeconds()
                        let serverNow = m1Result.serverDateEpochSeconds ?? (Date().timeIntervalSince1970 + skew)

                        // Sanitize 1m (preserving native active-bucket formingCandle while keeping candles 100% closed)
                        let sanitized1m = CandleHygieneEngine.sanitize(
                            rawCandles: m1Result.candles,
                            symbol: asset.symbol,
                            marketClass: asset.marketClass,
                            timeframe: .m1,
                            providerName: m1Result.providerName,
                            serverNowEpochSeconds: serverNow,
                            clockSkewSeconds: skew,
                            asset: asset
                        )
                        let sanitizedHTF = CandleHygieneEngine.sanitize(
                            rawCandles: htfResult.candles,
                            symbol: asset.symbol,
                            marketClass: asset.marketClass,
                            timeframe: htfTF,
                            providerName: htfResult.providerName,
                            serverNowEpochSeconds: serverNow,
                            clockSkewSeconds: skew,
                            enforceMinimumBars: false,
                            asset: asset
                        )

                        // Locally derive 3m / 5m with strict constituent completeness + native forming bucket
                        let closedEntryBars: [Candle]
                        let formingEntryBar: Candle?
                        let derived5mBars = CandleHygieneEngine.resample1MTo5M(
                            m1Candles: sanitized1m.candles,
                            serverNowEpochSeconds: serverNow
                        )
                        switch entryTF {
                        case .m1:
                            closedEntryBars = sanitized1m.candles
                            formingEntryBar = sanitized1m.formingCandle
                        case .m3:
                            closedEntryBars = CandleHygieneEngine.resample1MTo3M(
                                m1Candles: sanitized1m.candles,
                                serverNowEpochSeconds: serverNow
                            )
                            formingEntryBar = CandleHygieneEngine.resampleActiveFormingBucket(
                                m1Candles: sanitized1m.candles,
                                formingM1Candle: sanitized1m.formingCandle,
                                targetTimeframe: .m3,
                                marketClass: asset.marketClass,
                                serverNowEpochSeconds: serverNow
                            )
                        case .m5:
                            closedEntryBars = derived5mBars
                            formingEntryBar = CandleHygieneEngine.resampleActiveFormingBucket(
                                m1Candles: sanitized1m.candles,
                                formingM1Candle: sanitized1m.formingCandle,
                                targetTimeframe: .m5,
                                marketClass: asset.marketClass,
                                serverNowEpochSeconds: serverNow
                            )
                        default:
                            closedEntryBars = sanitized1m.candles
                            formingEntryBar = sanitized1m.formingCandle
                        }

                        // Optional Crypto Order Flow snapshot
                        var ofSnap: OrderFlowSnapshot? = nil
                        if asset.marketClass == .crypto && orderFlowOn {
                            ofSnap = await ofAdapter.fetchSnapshot(symbol: asset.symbol, assetClass: asset.marketClass)
                        }

                        let tier1Bars: [Candle] = (entryTF == .m1) ? derived5mBars : sanitizedHTF.candles
                        let tier1TF: Timeframe = (entryTF == .m1) ? .m5 : htfTF
                        let tier2Bars: [Candle] = (entryTF == .m1) ? sanitizedHTF.candles : []
                        let tier2TF: Timeframe? = (entryTF == .m1) ? htfTF : nil

                        let input = NextCandleScalpInput(
                            asset: asset,
                            timeframe: entryTF,
                            closedCandles: closedEntryBars,
                            formingCandle: formingEntryBar,
                            htfTier1Candles: tier1Bars,
                            htfTier2Candles: tier2Bars,
                            htfTier1Timeframe: tier1TF,
                            htfTier2Timeframe: tier2TF,
                            serverNowEpochSeconds: serverNow,
                            didReceiveBarCloseEvent: didReceiveBarCloseEvent,
                            payoffMode: payoffMode,
                            calendarEvents: calendarSnapshot,
                            liveBidAskSpreadBps: nil,
                            orderFlowSnapshot: ofSnap,
                            armedPreviewDirection: armedPreviewDir,
                            historicalResolvedCount: resolvedHistCount,
                            historicalWins: resolvedHistWins
                        )

                        let verdict = NextCandleScalpEngine.evaluate(input)
                        return SingleScalpOutcome(
                            asset: asset,
                            verdict: verdict,
                            closedEntryBars: closedEntryBars,
                            isStale: sanitized1m.report.isStale,
                            errorText: nil,
                            isOffline: false
                        )
                    } catch {
                        let offline = NetworkReachabilityMonitor.isOfflineError(error)
                        return SingleScalpOutcome(
                            asset: asset,
                            verdict: nil,
                            closedEntryBars: [],
                            isStale: offline,
                            errorText: error.localizedDescription,
                            isOffline: offline
                        )
                    }
                }
            }

            let initial = min(Self.maxScanAssetConcurrency, targetAssets.count)
            for _ in 0..<initial { enqueueNext() }

            while let outcome = await group.next() {
                if Task.isCancelled || generation != scalpScanGeneration {
                    group.cancelAll()
                    break
                }
                if outcome.isOffline {
                    lastScalpScanError = "Offline while scanning \(outcome.asset.symbol): \(outcome.errorText ?? "No connection")"
                    isScalpFeedStale = true
                    group.cancelAll()
                    break
                }
                if outcome.isStale { sawStale = true }
                if let err = outcome.errorText {
                    errors.append("\(outcome.asset.symbol): \(err)")
                }
                if !outcome.closedEntryBars.isEmpty {
                    let tail = Array(outcome.closedEntryBars.suffix(Self.maxCachedBarsPerSymbol))
                    closedCandlesMap[outcome.asset.symbol] = tail
                    cachedScalpCandlesBySymbol[outcome.asset.symbol] = tail
                }
                if let v = outcome.verdict {
                    verdicts.append(v)
                    if v.isArmedPreview && v.verdict.isActionable {
                        armedPreviewDirectionBySymbol[v.symbol] = v.direction
                    } else if !v.isArmedPreview {
                        armedPreviewDirectionBySymbol.removeValue(forKey: v.symbol)
                    }
                }
                enqueueNext()
            }
        }

        guard !Task.isCancelled, generation == scalpScanGeneration else { return }

        let ranked = verdicts.sorted { lhs, rhs in
            let rank: (ScalpActionVerdict) -> Int = { v in
                switch v {
                case .immediateBuy, .immediateSell: return 0
                case .waitForMarginBuy, .waitForMarginSell: return 1
                case .noTrade: return 2
                }
            }
            if rank(lhs.verdict) != rank(rhs.verdict) {
                return rank(lhs.verdict) < rank(rhs.verdict)
            }
            return lhs.convictionScore > rhs.convictionScore
        }

        self.scalpVerdicts = ranked
        self.isScalpFeedStale = sawStale

        let selectedSym = settings.payload.scalpSelectedSymbol
        let primaryVerdict = ranked.first { $0.symbol == selectedSym } ?? ranked.first
        applyActiveScalpVerdict(primaryVerdict)

        if ranked.isEmpty && !errors.isEmpty {
            self.lastScalpScanError = errors.prefix(2).joined(separator: " · ")
        }

        // Reconcile & persist strictly in the isolated Scalp Journal (never touches Main Journal or Main Calibration!)
        _ = scalpJournalCoordinator.reconcileNextCandleOutcomes(
            closedCandlesBySymbol: closedCandlesMap,
            timeframe: entryTF
        )
        for v in ranked where v.verdict.isActionable && !v.isArmedPreview {
            scalpJournalCoordinator.recordNextCandleVerdict(v)
        }
        self.scalpSectionStats = scalpJournalCoordinator.sectionStats
        self.scalpPsychologySummary = scalpJournalCoordinator.scalpPsychology

        acquireActivePositionsLiveFeed()
    }

    public func applyActiveScalpVerdict(_ verdict: NextCandleScalpVerdict?) {
        self.activeScalpVerdict = verdict
        if let v = verdict, v.verdict.isWaitForMargin, let guardState = v.antiFlipGuard {
            self.activeScalpAntiFlipGuard = guardState
            livePriceService.setScalpMarginArmed(true, symbol: v.symbol)
        } else {
            self.activeScalpAntiFlipGuard = nil
            livePriceService.setScalpMarginArmed(false, symbol: nil)
        }

        if let v = verdict, v.isArmedPreview && v.verdict.isActionable {
            emitScalpHaptic(.armedPreview)
        }
        refreshActiveScalpFeedEvaluation()
    }

    public func refreshActiveScalpFeedEvaluation(nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) {
        let sym = activeScalpVerdict?.symbol ?? settings.payload.scalpSelectedSymbol
        let tf = settings.payload.scalpEntryTimeframe.isScalpingTimeframe ? settings.payload.scalpEntryTimeframe : .m1
        let marketClass = WatchlistDefaults.descriptor(for: sym)?.marketClass ?? .crypto
        if let quote = livePriceService.quotes[sym] {
            self.activeScalpFeedEvaluation = quote.evaluateScalpFeed(
                marketClass: marketClass,
                timeframe: tf,
                nowEpochSeconds: nowEpochSeconds
            )
        } else {
            self.activeScalpFeedEvaluation = nil
        }
    }

    public func handleScalpMarginTick(_ quote: LivePriceQuote) {
        guard let active = activeScalpVerdict, active.symbol == quote.symbol else { return }
        let eval = quote.evaluateScalpFeed(
            marketClass: active.marketClass,
            timeframe: active.timeframe,
            nowEpochSeconds: Date().timeIntervalSince1970
        )
        self.activeScalpFeedEvaluation = eval

        // TradFi polling-lag Static Level Only guard: disable 1m live micro-bounce triggering
        if eval.isStaticLevelOnly && active.timeframe == .m1 {
            return
        }

        guard var guardState = activeScalpAntiFlipGuard, !guardState.state.isTerminal else { return }
        let transition = guardState.processTick(price: quote.price, tickEpochSeconds: quote.asOfEpochSeconds)
        self.activeScalpAntiFlipGuard = guardState

        if transition.didChangeState {
            switch transition.currentState {
            case .marginRejectedTrigger(let triggerPrice):
                emitScalpHaptic(.marginRejectedExecute)
                scalpJournalCoordinator.recordNextCandleVerdict(active, marginFillPrice: triggerPrice)
                livePriceService.setScalpMarginArmed(false, symbol: nil)
            case .invalidatedTooDeep:
                emitScalpHaptic(.invalidated)
                livePriceService.setScalpMarginArmed(false, symbol: nil)
            case .missedRunaway, .missedCutoff:
                livePriceService.setScalpMarginArmed(false, symbol: nil)
            case .waitingForZone, .inMarginZone:
                break
            }
        }
    }

    private func emitScalpHaptic(_ event: ScalpHapticEvent) {
        self.scalpHapticEvent = event
        self.scalpHapticToken &+= 1
    }

    public func triggerScalpScan() {
        activeScalpScanTask?.cancel()
        activeScalpScanTask = Task { [weak self] in
            await self?.scanScalpMarkets()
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
        let keepScalp = Set(scalpSignals.map(\.symbol)).union(scalpJournalCoordinator.openTrackedSymbols)
        cachedScalpCandlesBySymbol = cachedScalpCandlesBySymbol.reduce(into: [:]) { acc, pair in
            if keepScalp.contains(pair.key) {
                acc[pair.key] = Array(pair.value.suffix(120))
            }
        }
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
        livePriceService.onScalpMarginTick = { [weak self] quote in
            guard let self else { return }
            self.handleScalpMarginTick(quote)
        }
        livePriceService.onBinanceBarClosed = { [weak self] symbol, _ in
            guard let self else { return }
            if self.activeScalpVerdict?.symbol == symbol && !self.isScalpScanning {
                Task { [weak self] in
                    await self?.scanScalpMarkets(didReceiveBarCloseEvent: true)
                }
            }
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
                let liveMap = self.currentLivePricesMap()
                await self.journalCoordinator.reconcileClosedCandles(
                    candlesBySymbol: self.cachedClosedCandlesBySymbol,
                    candlesTimeframe: self.settings.payload.entryTimeframe,
                    livePrices: liveMap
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
        let trackedSyms = journalCoordinator.openTrackedSymbols
        let scalpTrackedSyms = scalpJournalCoordinator.openTrackedSymbols
        let openJournalSyms = journalEntries.filter { $0.outcome == .open }.map(\.symbol)
        let combined = Array(Set(trackedSyms + scalpTrackedSyms + openJournalSyms)).sorted()
        if combined.isEmpty {
            livePriceService.release(owner: "positions_monitor")
        } else {
            livePriceService.acquire(owner: "positions_monitor", symbols: combined)
        }
    }

    private func currentLivePricesMap() -> [String: Double] {
        var map: [String: Double] = [:]
        let symbols = Set(
            signals.map(\.symbol)
            + scalpSignals.map(\.symbol)
            + journalCoordinator.openTrackedSymbols
            + scalpJournalCoordinator.openTrackedSymbols
        )
        for sym in symbols {
            if let q = livePriceService.quotes[sym], q.price.isFinite, q.price > 0 {
                map[sym] = q.price
            } else if let c = cachedClosedCandlesBySymbol[sym]?.last?.close ?? cachedScalpCandlesBySymbol[sym]?.last?.close,
                      c.isFinite, c > 0 {
                map[sym] = c
            }
        }
        return map
    }

    public func handleLivePriceTick(_ quote: LivePriceQuote) {
        journalCoordinator.enqueueLiveQuote(quote)
        scalpJournalCoordinator.enqueueLiveQuote(quote)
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
        self.scalpJournalCoordinator.loadFromStore()
        self.scalpSectionStats = scalpJournalCoordinator.sectionStats
        self.scalpPsychologySummary = scalpJournalCoordinator.scalpPsychology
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
            : BackupArchiveService.buildTrackedJournalCSV(entries: tracked)
        return BackupArchiveService.writeCSVToTemporaryFile(content: csv, filename: "Confluence_Trade_Journal.csv")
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
        let reconciled = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: enriched,
            journalEntries: trackedEntries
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
            let htfTF = self.settings.payload.htfTimeframe
            let orderFlowOn = self.settings.payload.isOrderFlowEnabled

            var weights: [String: Double] = [:]
            for stat in self.calibrationSummary.strategyRankings where stat.totalResolved >= 5 {
                weights[stat.strategyId] = max(0.65, min(1.40, 0.5 + stat.winRate))
            }
            let engineConfig = self.settings.buildEngineConfig(reliabilityWeights: weights)
            let calEvents = self.calendarEvents
            let newsItems = self.breakingNews
            let fgSnap = self.fearGreed
            let nowEpoch = Date().timeIntervalSince1970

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
                        if let fresh = await self.orderFlowAdapter.fetchSnapshot(symbol: asset.symbol, assetClass: .crypto) {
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

            let evalTask = Task.detached(priority: .userInitiated) { () -> (signals: [TradeSignal], evaluatedSymbols: Set<String>) in
                var out: [TradeSignal] = []
                var evalSyms: Set<String> = []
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
                    if let sig = SignalEngine.evaluateSanitized(
                        asset: asset,
                        entryCandles: entryBars,
                        htfCandles: htfBars,
                        timeframe: entryTF,
                        htfTimeframe: htfTF,
                        positioning: nil,
                        calendarEvents: calEvents,
                        breakingNews: newsItems,
                        fearGreed: fg,
                        config: engineConfig,
                        dataProvider: provider,
                        isMarketClosed: !SessionCalendar.sessionStatus(asset: asset, at: nowEpoch).isOpen,
                        nowEpochSeconds: nowEpoch,
                        orderFlowSnapshot: cryptoOF,
                        isLiveEvaluation: true
                    ) {
                        out.append(sig)
                    }
                }
                return (out, evalSyms)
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
                }
                // Replace matching-timeframe signals for ALL evaluated symbols (removing stale signals that now evaluate to nil)
                var merged = self.signals.filter { !($0.timeframe == entryTF && evaluatedSymbols.contains($0.symbol)) }
                merged.insert(contentsOf: bySymbol.values, at: 0)
                self.signals = merged.sorted { $0.generatedAtEpochSeconds > $1.generatedAtEpochSeconds }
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
        macroNewsRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.macroNewsRefreshTask = nil }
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
                cryptoOrderFlowSnap = await orderFlowAdapter.fetchSnapshot(symbol: asset.symbol, assetClass: asset.marketClass)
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
                lastScanDate = Date()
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
        var weights: [String: Double] = [:]
        for stat in calibrationSummary.strategyRankings where stat.totalResolved >= 15 {
            let shrunkWinRate = (Double(stat.wins) + 10.0) / (Double(stat.totalResolved) + 20.0)
            weights[stat.strategyId] = max(0.75, min(1.30, 0.5 + shrunkWinRate))
        }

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

                        // Optional AI second-opinion ONLY on new Strong Signals or Trap Alerts when enabled
                        if isNew,
                           settings.payload.geminiEnabled,
                           let key = aiAPIKey, !key.isEmpty,
                           (signal.category == .strongSignal || signal.category == .trapAlert) {
                            let client = aiClient(for: activeAIProvider)
                            if let judgment = try? await client.judgeSignal(
                                signal,
                                apiKey: key,
                                dailyLimit: settings.payload.geminiDailyCallLimit,
                                modelID: settings.payload.aiModelID
                            ) {
                                signal = signal.withAIJudgment(judgment, threshold: settings.payload.geminiConfirmationThreshold)
                                self.geminiDailyCallsUsed = AIDailyUsageTracker.currentCount()
                            } else {
                                diagnosticLog.log(.warn, category: .ai, message: "\(activeAIProvider.shortLabel) second-opinion skipped or failed for \(signal.symbol).")
                            }
                            if Task.isCancelled || generation != scanGeneration {
                                group.cancelAll()
                                break
                            }
                        }

                        if let existingGenAt = self.signals.first(where: { $0.fingerprint == signal.fingerprint })?.generatedAtEpochSeconds,
                           existingGenAt.isFinite, existingGenAt > 0 {
                            signal = signal.withGeneratedAt(existingGenAt)
                        }
                        signal = store.upsertSignal(signal)
                        scannedSignals.append(signal)

                        if isNew && (signal.category == .strongSignal || signal.category == .trapAlert) {
                            newlyArrivedSignalIds.insert(signal.id)
                            await dispatchArrivalFeedback(for: signal, isBackground: isBackground)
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

        // 4. Passively evaluate prior signals (strong, traps, weak/filtered for stats, and news setups)
        // strictly against sanitized closed candles (zero lookahead). Weak/filtered signals stay hidden from
        // the feed and never fire notifications when "Show Weak / Filtered" is OFF.
        let existingOutcomesById = Dictionary(
            store.fetchOutcomeRecords().map { ($0.signalId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let persisted = store.fetchSignals(limit: 250)
        for prior in persisted where prior.levels != nil {
            if let existing = existingOutcomesById[prior.fingerprint], existing.isTerminal {
                continue
            }
            guard prior.timeframe == entryTF,
                  let freshBars = sanitizedClosedBySymbol[prior.symbol], !freshBars.isEmpty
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

        // Auto-capture scanned setups/traps into the 3-section Signal Journal & reconcile open trades
        let postScanNow = Date().timeIntervalSince1970
        let livePriceMap = currentLivePricesMap()
        let capturedJournalCount = journalCoordinator.captureFromScan(
            signals: scannedSignals,
            traps: scannedTraps,
            candlesBySymbol: sanitizedClosedBySymbol,
            livePrices: livePriceMap,
            timeframe: entryTF,
            activeProfileKey: settings.activeStrategyProfile.profileKey,
            regimeBySymbol: regimeBySymbol,
            providerBySymbol: providerBySymbol,
            now: postScanNow
        )
        await journalCoordinator.reconcileClosedCandles(
            candlesBySymbol: sanitizedClosedBySymbol,
            candlesTimeframe: entryTF,
            livePrices: livePriceMap,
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
        recomputeCalibration()
        recomputeCorrelations()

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
        dismissedSignalFingerprints.insert(fingerprint)
        store.deleteSignal(fingerprint: fingerprint)
        signals.removeAll { $0.fingerprint == fingerprint }
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Deleted signal card \(fingerprint) (Calibration Stats preserved).")
    }

    public func deleteSignals(fingerprints: Set<String>) {
        guard !fingerprints.isEmpty else { return }
        dismissedSignalFingerprints.formUnion(fingerprints)
        store.deleteSignals(fingerprints: fingerprints)
        signals.removeAll { fingerprints.contains($0.fingerprint) }
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Deleted \(fingerprints.count) selected signal card(s) (Calibration Stats preserved).")
    }

    public func deleteSignals(in category: SignalCategory) {
        let matching = Set(signals.filter { $0.category == category }.map(\.fingerprint))
        dismissedSignalFingerprints.formUnion(matching)
        store.deleteSignals(category: category)
        signals.removeAll { $0.category == category }
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Cleared \(category.rawValue) tab (\(matching.count) cards; Calibration Stats preserved).")
    }

    public func deleteAllSignals() {
        dismissedSignalFingerprints.formUnion(signals.map(\.fingerprint))
        store.deleteAllSignals()
        signals = []
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Cleared all signal cards from Signals feed (Calibration Stats preserved).")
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

        let entryTF = settings.payload.entryTimeframe
        let htfTF = settings.payload.htfTimeframe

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

        var weights: [String: Double] = [:]
        for stat in calibrationSummary.strategyRankings where stat.totalResolved >= 5 {
            weights[stat.strategyId] = max(0.65, min(1.40, 0.5 + stat.winRate))
        }
        let config = settings.buildEngineConfig(reliabilityWeights: weights)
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
            serverNowEpochSeconds: serverNow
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
