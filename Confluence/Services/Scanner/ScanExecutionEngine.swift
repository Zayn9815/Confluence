import Foundation
import os
import SignalEngine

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

public struct CachedPositioningSnapshot: Sendable {
    public let okx: OKXDerivativesSnapshot?
    public let cot: [CFTCCOTRecord]
    public let fetchedAtEpochSeconds: TimeInterval

    public init(
        okx: OKXDerivativesSnapshot?,
        cot: [CFTCCOTRecord],
        fetchedAtEpochSeconds: TimeInterval
    ) {
        self.okx = okx
        self.cot = cot
        self.fetchedAtEpochSeconds = fetchedAtEpochSeconds
    }
}

public struct ScanBatchRequest: Sendable {
    public let generation: UInt64
    public let isBackground: Bool
    public let assets: [AssetDescriptor]
    public let entryTF: Timeframe
    public let htfTF: Timeframe
    public let cryptoPrimary: CryptoExchangePreference
    public let tradFiPref: TradFiProviderPreference
    public let positioningOn: Bool
    public let engineConfig: EngineConfig
    public let calendarEvents: [EconomicEvent]
    public let breakingNews: [BreakingNewsItem]
    public let fearGreed: FearGreedSnapshot?
    public let dedupHistory: [DeduplicationHistoryEntry]
    public let existingGeneratedAtByFP: [String: TimeInterval]
    public let dismissedFingerprints: Set<String>
    public let calibrator: ConfidenceCalibrator
    public let aiEnabled: Bool
    public let aiProvider: AIProviderOption
    public let aiAPIKey: String?
    public let aiModelID: String
    public let aiDailyLimit: Int
    public let aiConfirmThreshold: Double
}

public struct ScannedTrapRecord: Sendable {
    public let trap: BehavioralTrap
    public let timeframe: Timeframe
    public let positioningContext: String
    public let candles: [Candle]
    public let atrApprox: Double
    public let trapKey: String
}

public struct ScanBatchResult: Sendable {
    public let generation: UInt64
    public let scannedSignals: [TradeSignal]
    public let newlyArrivedSignals: [TradeSignal]
    public let activeTraps: [BehavioralTrap]
    public let trapRecords: [ScannedTrapRecord]
    public let sanitizedClosedBySymbol: [String: [Candle]]
    public let sanitizedHTFBySymbol: [String: [Candle]]
    public let providerBySymbol: [String: String]
    public let regimeBySymbol: [String: MarketRegime]
    public let positioningBySymbol: [String: CachedPositioningSnapshot]
    public let orderFlowBySymbol: [String: OrderFlowSnapshot]
    public let feedHealthSnapshot: [FeedHealthEntry]
    public let errors: [String]
    public let succeededAssetCount: Int
    public let abortedOffline: Bool
    public let wasCancelled: Bool
    public let serverNowEpochSeconds: TimeInterval
    public let diagnosticLogs: [(DiagnosticSeverity, DiagnosticCategory, String)]
    public let aiDailyCallsUsed: Int?

    public func completedCleanly(requestedAssetCount: Int) -> Bool {
        !wasCancelled && !abortedOffline && (requestedAssetCount == 0 || succeededAssetCount > 0)
    }
}

/// Actor owning bounded parallel multi-market OHLCV/positioning/order-flow/engine scanning,
/// multi-timeframe secondary reconciliation candle resolution, AI second-opinion/key discovery,
/// and force-unwrap-free parallel feed health diagnostics.
public actor ScanExecutionEngine {
    public static let maxScanAssetConcurrency: Int = 3
    public static let maxCachedBarsPerSymbol: Int = 300

    private let http: URLSessionHTTPClient
    private let reachability: NetworkReachabilityMonitor
    private let cryptoRouter: CryptoOHLCVRouter
    private let tradFiRouter: TradFiOHLCVRouter
    private let okxPositioning: OKXPositioningAdapter
    private let cftcCOT: CFTCCOTAdapter
    private let orderFlowAdapter: CryptoOrderFlowAdapter
    private let geminiClient: GeminiJudgeClient
    private let deepseekClient: OpenAICompatibleJudgeClient
    private let openRouterClient: OpenAICompatibleJudgeClient
    private let calendarService: EconomicCalendarService
    private let newsService: BreakingNewsService

    private var feedHealthMap: [String: FeedHealthEntry] = [:]
    private var activeGeneration: UInt64 = 0
    private var lastSecondaryFetchByKey: [SymbolTimeframeKey: TimeInterval] = [:]

    public init(
        http: URLSessionHTTPClient,
        reachability: NetworkReachabilityMonitor,
        cryptoRouter: CryptoOHLCVRouter,
        tradFiRouter: TradFiOHLCVRouter,
        okxPositioning: OKXPositioningAdapter,
        cftcCOT: CFTCCOTAdapter,
        orderFlowAdapter: CryptoOrderFlowAdapter,
        geminiClient: GeminiJudgeClient,
        deepseekClient: OpenAICompatibleJudgeClient,
        openRouterClient: OpenAICompatibleJudgeClient,
        calendarService: EconomicCalendarService,
        newsService: BreakingNewsService
    ) {
        self.http = http
        self.reachability = reachability
        self.cryptoRouter = cryptoRouter
        self.tradFiRouter = tradFiRouter
        self.okxPositioning = okxPositioning
        self.cftcCOT = cftcCOT
        self.orderFlowAdapter = orderFlowAdapter
        self.geminiClient = geminiClient
        self.deepseekClient = deepseekClient
        self.openRouterClient = openRouterClient
        self.calendarService = calendarService
        self.newsService = newsService
    }

    public nonisolated var isOnline: Bool {
        reachability.isOnline
    }

    public func estimatedClockSkewSeconds() async -> TimeInterval {
        await http.estimatedClockSkewSeconds()
    }

    public func dailyAIUsageCount() async -> Int {
        await geminiClient.dailyUsageCount()
    }

    public func refreshCOTManually() async {
        try? await cftcCOT.refreshAllTrackedContracts()
    }

    public func fetchFreshOrderFlowSnapshot(symbol: String, assetClass: MarketClass) async -> OrderFlowSnapshot? {
        await orderFlowAdapter.fetchSnapshot(symbol: symbol, assetClass: assetClass)
    }

    public func testAIProviderKey(provider: AIProviderOption, apiKey: String) async throws -> [AIModelInfo] {
        try await aiClient(for: provider).listModels(apiKey: apiKey)
    }

    public func recordExternalFeedHealth(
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
    ) -> [FeedHealthEntry] {
        updateFeedHealthEntry(
            key: key,
            displayName: displayName,
            success: success,
            didFallback: didFallback,
            latencyMs: latencyMs,
            detail: detail,
            droppedFormingBars: droppedFormingBars,
            closedBarCount: closedBarCount,
            lastBarEpochSeconds: lastBarEpochSeconds,
            errorText: errorText
        )
        return sortedFeedHealthSnapshot()
    }

    // MARK: - Pure Static Helpers (Preserved for Direct Unit Tests)

    /// Fetches OKX derivatives and cached CFTC COT positioning independently based on enabled strategies
    /// so assets declaring both (e.g. `BTC/USDT` with OKX swap + CME `133741`) always receive COT fallback
    /// whenever OKX is unavailable, geoblocked, neutral, or disabled.
    public nonisolated static func fetchPositioningFeeds(
        asset: AssetDescriptor,
        entryTF: Timeframe,
        positioningOn: Bool,
        enabledStrategies: Set<StrategyID>,
        okxPositioning: OKXPositioningAdapter,
        cftcCOT: CFTCCOTAdapter
    ) async -> (okx: OKXDerivativesSnapshot?, cot: [CFTCCOTRecord]) {
        guard positioningOn else { return (nil, []) }

        let shouldFetchOKX = enabledStrategies.contains(.positioningOkx) && asset.okxSwapInstId != nil
        let shouldFetchCOT = enabledStrategies.contains(.positioningCot) && asset.cftcContractCode != nil

        if shouldFetchOKX && shouldFetchCOT,
           let swapId = asset.okxSwapInstId,
           let code = asset.cftcContractCode {
            let oiPeriod = (entryTF == .d1) ? "1Dutc" : (entryTF == .h4 ? "4H" : "1H")
            async let okxTask: OKXDerivativesSnapshot? = try? await okxPositioning.fetchSnapshot(instId: swapId, period: oiPeriod)
            async let cotTask: [CFTCCOTRecord] = (try? await cftcCOT.records(for: code)) ?? []
            let (okx, cot) = await (okxTask, cotTask)
            return (okx, cot)
        }

        var okxSnap: OKXDerivativesSnapshot? = nil
        var cotRecords: [CFTCCOTRecord] = []
        if shouldFetchOKX, let swapId = asset.okxSwapInstId {
            let oiPeriod = (entryTF == .d1) ? "1Dutc" : (entryTF == .h4 ? "4H" : "1H")
            okxSnap = try? await okxPositioning.fetchSnapshot(instId: swapId, period: oiPeriod)
        }
        if shouldFetchCOT, let code = asset.cftcContractCode {
            cotRecords = (try? await cftcCOT.records(for: code)) ?? []
        }
        return (okxSnap, cotRecords)
    }

    /// Prefers pre-verified per-response `verifiedClockSkewSeconds` over rolling median `fallbackClockSkewSeconds`.
    public nonisolated static func resolveServerClock(
        verifiedClockSkewSeconds: TimeInterval?,
        nowLocalEpochSeconds: TimeInterval,
        fallbackClockSkewSeconds: TimeInterval
    ) -> (serverNow: TimeInterval, clockSkew: TimeInterval) {
        if let verifiedSkew = verifiedClockSkewSeconds, verifiedSkew.isFinite {
            return (nowLocalEpochSeconds + verifiedSkew, verifiedSkew)
        }
        let safeFallback = fallbackClockSkewSeconds.isFinite ? fallbackClockSkewSeconds : 0.0
        return (nowLocalEpochSeconds + safeFallback, safeFallback)
    }

    // MARK: - Multi-Market Batch Scan Execution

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

    private func isGenerationSuperseded(_ generation: UInt64) -> Bool {
        generation < activeGeneration
    }

    public func executeScan(
        _ request: ScanBatchRequest,
        onProgress: @escaping @Sendable (MarketClass, Int, Int) -> Void,
        onLog: @escaping ProviderLogHook
    ) async -> ScanBatchResult {
        activeGeneration = max(activeGeneration, request.generation)

        let assets = request.assets
        var totalByMarket: [MarketClass: Int] = [:]
        var doneByMarket: [MarketClass: Int] = [:]
        for asset in assets {
            totalByMarket[asset.marketClass, default: 0] += 1
        }
        for (market, count) in totalByMarket {
            onProgress(market, 0, count)
        }

        let dedupTuples: [(fingerprint: String, symbol: String, direction: TradeDirection, epochSeconds: TimeInterval)] =
            request.dedupHistory.map { ($0.fingerprint, $0.symbol, $0.direction, $0.epochSeconds) }

        var scannedSignals: [TradeSignal] = []
        var newlyArrivedSignals: [TradeSignal] = []
        var activeTraps: [BehavioralTrap] = []
        var trapRecords: [ScannedTrapRecord] = []
        var sanitizedClosedBySymbol: [String: [Candle]] = [:]
        var sanitizedHTFBySymbol: [String: [Candle]] = [:]
        var providerBySymbol: [String: String] = [:]
        var regimeBySymbol: [String: MarketRegime] = [:]
        var positioningBySymbol: [String: CachedPositioningSnapshot] = [:]
        var orderFlowBySymbol: [String: OrderFlowSnapshot] = [:]
        var errors: [String] = []
        var diagnosticLogs: [(DiagnosticSeverity, DiagnosticCategory, String)] = []
        var succeededAssetCount = 0
        var abortedOffline = false
        var wasCancelled = false
        var latestServerNow = Date().timeIntervalSince1970
        var updatedAICallsUsed: Int? = nil

        let offlineTrip = OSAllocatedUnfairLock<Bool>(initialState: false)
        let httpClient = self.http
        let cRouter = self.cryptoRouter
        let tRouter = self.tradFiRouter
        let okxAdapter = self.okxPositioning
        let cotAdapter = self.cftcCOT
        let ofAdapter = self.orderFlowAdapter

        var nextIndex = 0
        await withTaskGroup(of: AssetScanOutcome.self) { group in
            func enqueueNext() {
                guard nextIndex < assets.count else { return }
                let alreadyOffline = offlineTrip.withLock { $0 }
                guard !alreadyOffline, !Task.isCancelled, !self.isGenerationSuperseded(request.generation) else { return }
                let asset = assets[nextIndex]
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    await Self.scanSingleAsset(
                        asset: asset,
                        entryTF: request.entryTF,
                        htfTF: request.htfTF,
                        cryptoPrimary: request.cryptoPrimary,
                        tradFiPref: request.tradFiPref,
                        positioningOn: request.positioningOn,
                        engineConfig: request.engineConfig,
                        calendarEvents: request.calendarEvents,
                        breakingNews: request.breakingNews,
                        fearGreed: request.fearGreed,
                        http: httpClient,
                        cryptoRouter: cRouter,
                        tradFiRouter: tRouter,
                        okxPositioning: okxAdapter,
                        cftcCOT: cotAdapter,
                        orderFlowAdapter: ofAdapter,
                        logHook: onLog
                    )
                }
            }

            let initialCount = min(Self.maxScanAssetConcurrency, assets.count)
            for _ in 0..<initialCount {
                enqueueNext()
            }

            while let outcome = await group.next() {
                if Task.isCancelled || self.isGenerationSuperseded(request.generation) {
                    wasCancelled = true
                    group.cancelAll()
                    break
                }

                switch outcome {
                case .cancelled:
                    wasCancelled = true

                case .offline(let asset, let reason):
                    let wasTripped = offlineTrip.withLock { state in
                        let prev = state
                        state = true
                        return prev
                    }
                    if !wasTripped {
                        abortedOffline = true
                        diagnosticLogs.append((
                            .warn,
                            request.isBackground ? .background : .feed,
                            "Scan aborted: network connection lost while fetching \(asset.symbol) (\(reason))."
                        ))
                        updateFeedHealthEntry(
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
                    diagnosticLogs.append((.error, .feed, msg))
                    updateFeedHealthEntry(
                        key: "ohlcv_\(asset.marketClass.rawValue)",
                        displayName: "\(asset.marketClass.displayName) OHLCV",
                        success: false,
                        latencyMs: elapsedMs,
                        detail: "\(asset.symbol) failed",
                        errorText: errText
                    )
                    doneByMarket[asset.marketClass, default: 0] += 1
                    onProgress(asset.marketClass, doneByMarket[asset.marketClass, default: 0], totalByMarket[asset.marketClass, default: 1])
                    enqueueNext()

                case .success(let res):
                    let asset = res.asset
                    succeededAssetCount += 1
                    latestServerNow = max(latestServerNow, res.serverNow)

                    if let snap = res.orderFlowSnap {
                        orderFlowBySymbol[asset.symbol] = snap
                    }
                    if res.okxSnap != nil || !res.cotRecords.isEmpty {
                        positioningBySymbol[asset.symbol] = CachedPositioningSnapshot(
                            okx: res.okxSnap,
                            cot: res.cotRecords,
                            fetchedAtEpochSeconds: res.serverNow
                        )
                    }

                    let cappedEntry = Array(res.sanitizedEntry.candles.suffix(Self.maxCachedBarsPerSymbol))
                    sanitizedClosedBySymbol[asset.symbol] = cappedEntry

                    let sanitizedHTF = CandleHygieneEngine.sanitize(
                        rawCandles: res.htfCandles,
                        symbol: asset.symbol,
                        marketClass: asset.marketClass,
                        timeframe: request.htfTF,
                        providerName: res.entryResult.providerName,
                        serverNowEpochSeconds: res.serverNow,
                        clockSkewSeconds: 0,
                        enforceMinimumBars: false,
                        asset: asset
                    )
                    sanitizedHTFBySymbol[asset.symbol] = sanitizedHTF.report.isUsable
                        ? Array(sanitizedHTF.candles.suffix(Self.maxCachedBarsPerSymbol))
                        : []

                    providerBySymbol[asset.symbol] = res.entryResult.providerName
                    regimeBySymbol[asset.symbol] = res.output.regimeAssessment.regime

                    updateFeedHealthEntry(
                        key: "ohlcv_\(res.entryResult.providerName)",
                        displayName: "OHLCV · \(res.entryResult.providerName)",
                        success: true,
                        didFallback: res.entryResult.didFallback,
                        latencyMs: res.entryResult.latencyMs,
                        detail: "\(asset.symbol) \(request.entryTF.displayLabel) · \(res.sanitizedEntry.candles.count) closed bars",
                        droppedFormingBars: res.sanitizedEntry.report.droppedOpenBars,
                        closedBarCount: res.sanitizedEntry.candles.count,
                        lastBarEpochSeconds: res.sanitizedEntry.candles.last?.closeTimeEpochSeconds
                    )

                    if res.sanitizedEntry.report.droppedOpenBars > 0 {
                        diagnosticLogs.append((
                            .info,
                            .engine,
                            "\(asset.symbol) \(request.entryTF.displayLabel) (\(res.entryResult.providerName)): dropped \(res.sanitizedEntry.report.droppedOpenBars) forming bar(s)."
                        ))
                    }

                    let atrApprox = res.sanitizedEntry.candles.suffix(14).map { $0.high - $0.low }.reduce(0, +)
                        / Double(max(1, min(14, res.sanitizedEntry.candles.count)))
                    let posContext = res.okxSnap.map { "OKX Funding \(String(format: "%.4f%%", $0.currentFundingRate * 100))" }
                        ?? (!res.cotRecords.isEmpty ? "CFTC COT Active" : "Price-Action Only")

                    for trap in res.output.activeTraps {
                        let trapKey = "\(trap.symbol)|\(request.entryTF.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
                        trapRecords.append(
                            ScannedTrapRecord(
                                trap: trap,
                                timeframe: request.entryTF,
                                positioningContext: posContext,
                                candles: cappedEntry,
                                atrApprox: atrApprox,
                                trapKey: trapKey
                            )
                        )
                    }
                    activeTraps.append(contentsOf: res.output.activeTraps)

                    if var signal = res.output.signal, !request.dismissedFingerprints.contains(signal.fingerprint) {
                        if request.calibrator.isActive,
                           let calProb = request.calibrator.calibratedProbability(forRawScore: signal.confidencePercent) {
                            signal = signal.withCalibratedProbability(calProb, sampleCount: request.calibrator.sampleCount)
                        }

                        let isNew = !ConfluenceScorer.shouldSuppressDuplicate(
                            fingerprint: signal.fingerprint,
                            symbol: signal.symbol,
                            direction: signal.direction,
                            nowEpochSeconds: res.serverNow,
                            recentHistory: dedupTuples,
                            cooldownSeconds: request.engineConfig.signalCooldownSeconds
                        )

                        if isNew,
                           request.aiEnabled,
                           let key = request.aiAPIKey, !key.isEmpty,
                           (signal.category == .strongSignal || signal.category == .trapAlert) {
                            let client = aiClient(for: request.aiProvider)
                            if let judgment = try? await client.judgeSignal(
                                signal,
                                apiKey: key,
                                dailyLimit: request.aiDailyLimit,
                                modelID: request.aiModelID
                            ) {
                                signal = signal.withAIJudgment(judgment, threshold: request.aiConfirmThreshold)
                                updatedAICallsUsed = AIDailyUsageTracker.currentCount()
                            } else {
                                diagnosticLogs.append((
                                    .warn,
                                    .ai,
                                    "\(request.aiProvider.shortLabel) second-opinion skipped or failed for \(signal.symbol)."
                                ))
                            }
                            if Task.isCancelled || self.isGenerationSuperseded(request.generation) {
                                wasCancelled = true
                                group.cancelAll()
                                break
                            }
                        }

                        if let existingGenAt = request.existingGeneratedAtByFP[signal.fingerprint],
                           existingGenAt.isFinite, existingGenAt > 0 {
                            signal = signal.withGeneratedAt(existingGenAt)
                        }

                        scannedSignals.append(signal)
                        if isNew && (signal.category == .strongSignal || signal.category == .trapAlert) {
                            newlyArrivedSignals.append(signal)
                        }
                    }

                    doneByMarket[asset.marketClass, default: 0] += 1
                    onProgress(asset.marketClass, doneByMarket[asset.marketClass, default: 0], totalByMarket[asset.marketClass, default: 1])
                    enqueueNext()
                }
            }
        }

        if Task.isCancelled || isGenerationSuperseded(request.generation) {
            wasCancelled = true
        }

        return ScanBatchResult(
            generation: request.generation,
            scannedSignals: scannedSignals,
            newlyArrivedSignals: newlyArrivedSignals,
            activeTraps: activeTraps,
            trapRecords: trapRecords,
            sanitizedClosedBySymbol: sanitizedClosedBySymbol,
            sanitizedHTFBySymbol: sanitizedHTFBySymbol,
            providerBySymbol: providerBySymbol,
            regimeBySymbol: regimeBySymbol,
            positioningBySymbol: positioningBySymbol,
            orderFlowBySymbol: orderFlowBySymbol,
            feedHealthSnapshot: sortedFeedHealthSnapshot(),
            errors: errors,
            succeededAssetCount: succeededAssetCount,
            abortedOffline: abortedOffline,
            wasCancelled: wasCancelled,
            serverNowEpochSeconds: latestServerNow,
            diagnosticLogs: diagnosticLogs,
            aiDailyCallsUsed: updatedAICallsUsed
        )
    }

    // MARK: - Multi-Timeframe Secondary Candle Resolution

    /// Resolves closed candles for open trades/outcomes on non-primary timeframes (`15m`/`30m`/`1H`/`4H`/`1D`)
    /// so switching `entryTimeframe` never freezes outcome resolution on older-timeframe setups:
    /// 1. Reuse already-fetched HTF bars (`0` network).
    /// 2. Exact local causal resampling (`15m -> 30m`, `1H -> 4H`, `0` network).
    /// 3. Throttled per-`(symbol, timeframe)` secondary OHLCV fetch (at most once per closed bar of `tf`).
    public func fetchCandlesForSecondaryTimeframes(
        neededKeys: Set<SymbolTimeframeKey>,
        primaryEntryTF: Timeframe,
        primaryHTFTF: Timeframe,
        primaryClosedBySymbol: [String: [Candle]],
        primaryHTFBySymbol: [String: [Candle]],
        cryptoPrimary: CryptoExchangePreference,
        tradFiPref: TradFiProviderPreference,
        serverNow: TimeInterval,
        cache: MarketDataCacheAndReplayService,
        onLog: @escaping ProviderLogHook
    ) async -> [Timeframe: [String: [Candle]]] {
        var resolved: [Timeframe: [String: [Candle]]] = [:]
        var keysToFetch: [(key: SymbolTimeframeKey, asset: AssetDescriptor)] = []

        for key in neededKeys where key.timeframe != primaryEntryTF {
            guard let asset = WatchlistDefaults.descriptor(for: key.symbol) else { continue }

            // 1. Reuse already-fetched HTF bars (0 network)
            if key.timeframe == primaryHTFTF,
               let htfBars = primaryHTFBySymbol[key.symbol], !htfBars.isEmpty {
                resolved[key.timeframe, default: [:]][key.symbol] = htfBars
                await cache.storeCandles(htfBars, for: key.symbol, timeframe: key.timeframe)
                continue
            }

            // 2. Exact local causal resampling (0 network)
            if let primaryBars = primaryClosedBySymbol[key.symbol], !primaryBars.isEmpty {
                if key.timeframe == .m30 && primaryEntryTF == .m15 {
                    let resampled = CandleHygieneEngine.resample15MTo30M(
                        m15Candles: primaryBars,
                        serverNowEpochSeconds: serverNow
                    )
                    if !resampled.isEmpty {
                        resolved[key.timeframe, default: [:]][key.symbol] = resampled
                        await cache.storeCandles(resampled, for: key.symbol, timeframe: key.timeframe)
                        continue
                    }
                } else if key.timeframe == .h4 && primaryEntryTF == .h1 {
                    let resampled = CandleHygieneEngine.resample1HTo4H(
                        hourlyCandles: primaryBars,
                        serverNowEpochSeconds: serverNow,
                        marketClass: asset.marketClass
                    )
                    if !resampled.isEmpty {
                        resolved[key.timeframe, default: [:]][key.symbol] = resampled
                        await cache.storeCandles(resampled, for: key.symbol, timeframe: key.timeframe)
                        continue
                    }
                }
            }

            // 3. Throttled secondary cache check (<= 1 network fetch per closed bar of `tf`)
            let cachedBars = await cache.candles(for: key.symbol, timeframe: key.timeframe)
            let lastFetch = lastSecondaryFetchByKey[key] ?? 0
            if !cachedBars.isEmpty && (serverNow - lastFetch) < key.timeframe.seconds {
                resolved[key.timeframe, default: [:]][key.symbol] = cachedBars
                continue
            }

            keysToFetch.append((key, asset))
        }

        guard !keysToFetch.isEmpty else { return resolved }

        let cRouter = self.cryptoRouter
        let tRouter = self.tradFiRouter
        let fallbackSkew = await http.estimatedClockSkewSeconds()

        var nextIndex = 0
        await withTaskGroup(of: (SymbolTimeframeKey, [Candle], String?)?.self) { group in
            func enqueue() {
                guard nextIndex < keysToFetch.count, !Task.isCancelled else { return }
                let item = keysToFetch[nextIndex]
                nextIndex += 1
                group.addTask(priority: .utility) {
                    do {
                        let res: OHLCVFetchResult
                        if item.asset.marketClass == .crypto {
                            res = try await cRouter.fetchCandles(
                                asset: item.asset,
                                timeframe: item.key.timeframe,
                                primary: cryptoPrimary,
                                onLog: onLog
                            )
                        } else {
                            res = try await tRouter.fetchCandles(
                                asset: item.asset,
                                timeframe: item.key.timeframe,
                                preference: tradFiPref,
                                onLog: onLog
                            )
                        }
                        let clock = Self.resolveServerClock(
                            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds,
                            nowLocalEpochSeconds: Date().timeIntervalSince1970,
                            fallbackClockSkewSeconds: fallbackSkew
                        )
                        let sanitized = CandleHygieneEngine.sanitize(
                            rawCandles: res.candles,
                            symbol: item.asset.symbol,
                            marketClass: item.asset.marketClass,
                            timeframe: item.key.timeframe,
                            providerName: res.providerName,
                            serverNowEpochSeconds: clock.serverNow,
                            clockSkewSeconds: clock.clockSkew,
                            enforceMinimumBars: false,
                            asset: item.asset
                        )
                        return (item.key, Array(sanitized.candles.suffix(Self.maxCachedBarsPerSymbol)), res.providerName)
                    } catch {
                        return nil
                    }
                }
            }

            let initial = min(Self.maxScanAssetConcurrency, keysToFetch.count)
            for _ in 0..<initial { enqueue() }

            while let fetched = await group.next() {
                if let (key, bars, providerName) = fetched, !bars.isEmpty {
                    resolved[key.timeframe, default: [:]][key.symbol] = bars
                    lastSecondaryFetchByKey[key] = serverNow
                    await cache.storeCandles(bars, for: key.symbol, timeframe: key.timeframe, providerName: providerName)
                }
                enqueue()
            }
        }

        return resolved
    }

    // MARK: - Parallelized, Force-Unwrap-Free Feed Health Diagnostics

    private struct ProbeResult: Sendable {
        let key: String
        let displayName: String
        let success: Bool
        let didFallback: Bool
        let latencyMs: Double
        let detail: String
        let closedBarCount: Int
        let lastBarEpochSeconds: TimeInterval?
        let errorText: String?
    }

    public func runFeedHealthCheck(
        cryptoPrimary: CryptoExchangePreference,
        tradFiPref: TradFiProviderPreference
    ) async -> [FeedHealthEntry] {
        guard let btc = WatchlistDefaults.descriptor(for: "BTC/USDT"),
              let gold = WatchlistDefaults.descriptor(for: "XAU/USD")
        else {
            updateFeedHealthEntry(
                key: "health_config",
                displayName: "Watchlist Configuration",
                success: false,
                latencyMs: 0,
                detail: "Missing default BTC/USDT or XAU/USD descriptor",
                errorText: "Missing default watchlist descriptor"
            )
            return sortedFeedHealthSnapshot()
        }

        let cRouter = self.cryptoRouter
        let tRouter = self.tradFiRouter
        let okxAdapter = self.okxPositioning
        let cotAdapter = self.cftcCOT
        let calSvc = self.calendarService
        let newsSvc = self.newsService

        async let cryptoProbe: ProbeResult = {
            do {
                let res = try await cRouter.fetchCandles(
                    asset: btc,
                    timeframe: .h1,
                    limit: 10,
                    primary: cryptoPrimary
                )
                return ProbeResult(
                    key: "health_crypto",
                    displayName: "Crypto OHLCV (\(res.providerName))",
                    success: true,
                    didFallback: res.didFallback,
                    latencyMs: res.latencyMs,
                    detail: "\(res.candles.count) bars",
                    closedBarCount: res.candles.count,
                    lastBarEpochSeconds: res.candles.last?.closeTimeEpochSeconds,
                    errorText: nil
                )
            } catch {
                return ProbeResult(
                    key: "health_crypto",
                    displayName: "Crypto OHLCV",
                    success: false,
                    didFallback: false,
                    latencyMs: 0,
                    detail: error.localizedDescription,
                    closedBarCount: 0,
                    lastBarEpochSeconds: nil,
                    errorText: error.localizedDescription
                )
            }
        }()

        async let tradFiProbe: ProbeResult = {
            do {
                let res = try await tRouter.fetchCandles(
                    asset: gold,
                    timeframe: .h1,
                    preference: tradFiPref
                )
                return ProbeResult(
                    key: "health_tradfi",
                    displayName: "Metals/FX/Stocks (\(res.providerName))",
                    success: true,
                    didFallback: res.didFallback,
                    latencyMs: res.latencyMs,
                    detail: "\(res.candles.count) bars",
                    closedBarCount: res.candles.count,
                    lastBarEpochSeconds: res.candles.last?.closeTimeEpochSeconds,
                    errorText: nil
                )
            } catch {
                return ProbeResult(
                    key: "health_tradfi",
                    displayName: "Metals/FX/Stocks OHLCV",
                    success: false,
                    didFallback: false,
                    latencyMs: 0,
                    detail: error.localizedDescription,
                    closedBarCount: 0,
                    lastBarEpochSeconds: nil,
                    errorText: error.localizedDescription
                )
            }
        }()

        async let okxProbe: ProbeResult = {
            let start = Date()
            do {
                let snap = try await okxAdapter.fetchSnapshot(instId: "BTC-USDT-SWAP", period: "1H", forceRefresh: true)
                let ms = Date().timeIntervalSince(start) * 1000.0
                return ProbeResult(
                    key: "health_okx",
                    displayName: "OKX Funding & OI",
                    success: true,
                    didFallback: false,
                    latencyMs: ms,
                    detail: "Funding \(String(format: "%.4f%%", snap.currentFundingRate * 100))",
                    closedBarCount: 0,
                    lastBarEpochSeconds: nil,
                    errorText: nil
                )
            } catch {
                return ProbeResult(
                    key: "health_okx",
                    displayName: "OKX Funding & OI",
                    success: false,
                    didFallback: false,
                    latencyMs: 0,
                    detail: error.localizedDescription,
                    closedBarCount: 0,
                    lastBarEpochSeconds: nil,
                    errorText: error.localizedDescription
                )
            }
        }()

        async let cotProbe: ProbeResult = {
            let start = Date()
            do {
                let recs = try await cotAdapter.records(for: "088691", forceRefresh: true)
                let ms = Date().timeIntervalSince(start) * 1000.0
                return ProbeResult(
                    key: "health_cot",
                    displayName: "CFTC COT Socrata JSON",
                    success: !recs.isEmpty,
                    didFallback: false,
                    latencyMs: ms,
                    detail: "\(recs.count) weekly reports",
                    closedBarCount: 0,
                    lastBarEpochSeconds: nil,
                    errorText: recs.isEmpty ? "0 weekly reports" : nil
                )
            } catch {
                return ProbeResult(
                    key: "health_cot",
                    displayName: "CFTC COT Socrata JSON",
                    success: false,
                    didFallback: false,
                    latencyMs: 0,
                    detail: error.localizedDescription,
                    closedBarCount: 0,
                    lastBarEpochSeconds: nil,
                    errorText: error.localizedDescription
                )
            }
        }()

        async let calendarProbe: ProbeResult = {
            let start = Date()
            let cal = await calSvc.fetchCalendarEvents(minimumImportance: .medium)
            let ms = Date().timeIntervalSince(start) * 1000.0
            return ProbeResult(
                key: "calendar",
                displayName: "Economic Calendar (\(cal.sourceLabel))",
                success: !cal.events.isEmpty,
                didFallback: false,
                latencyMs: ms,
                detail: "\(cal.events.count) events",
                closedBarCount: 0,
                lastBarEpochSeconds: nil,
                errorText: cal.events.isEmpty ? "No events returned" : nil
            )
        }()

        async let newsProbe: ProbeResult = {
            let start = Date()
            let finnhubKey = await KeychainStore.shared.read(.finnhubAPIKey)
            let news = await newsSvc.fetchNewsAndSentiment(finnhubAPIKey: finnhubKey)
            let ms = Date().timeIntervalSince(start) * 1000.0
            return ProbeResult(
                key: "news",
                displayName: "Breaking News & Sentiment",
                success: !news.items.isEmpty,
                didFallback: false,
                latencyMs: ms,
                detail: "\(news.items.count) headlines",
                closedBarCount: 0,
                lastBarEpochSeconds: nil,
                errorText: news.items.isEmpty ? "No headlines returned" : nil
            )
        }()

        let probes = await [cryptoProbe, tradFiProbe, okxProbe, cotProbe, calendarProbe, newsProbe]
        for p in probes {
            updateFeedHealthEntry(
                key: p.key,
                displayName: p.displayName,
                success: p.success,
                didFallback: p.didFallback,
                latencyMs: p.latencyMs,
                detail: p.detail,
                closedBarCount: p.closedBarCount,
                lastBarEpochSeconds: p.lastBarEpochSeconds,
                errorText: p.errorText
            )
        }
        return sortedFeedHealthSnapshot()
    }

    // MARK: - Private Helpers

    private func aiClient(for provider: AIProviderOption) -> any AIJudgeClient {
        switch provider {
        case .gemini: return geminiClient
        case .deepseek: return deepseekClient
        case .openrouter: return openRouterClient
        }
    }

    private func updateFeedHealthEntry(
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
    }

    private func sortedFeedHealthSnapshot() -> [FeedHealthEntry] {
        feedHealthMap.values.sorted { $0.name < $1.name }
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

            let positioning = await fetchPositioningFeeds(
                asset: asset,
                entryTF: entryTF,
                positioningOn: positioningOn,
                enabledStrategies: engineConfig.enabledStrategies,
                okxPositioning: okxPositioning,
                cftcCOT: cftcCOT
            )
            let okxSnap = positioning.okx
            let cotRecords = positioning.cot

            var cryptoOrderFlowSnap: OrderFlowSnapshot? = nil
            if engineConfig.isOrderFlowEnabled && asset.marketClass == .crypto {
                cryptoOrderFlowSnap = await orderFlowAdapter.fetchSnapshot(symbol: asset.symbol, assetClass: asset.marketClass)
            }

            try Task.checkCancellation()
            let fallbackSkew = await http.estimatedClockSkewSeconds()
            let resolvedClock = resolveServerClock(
                verifiedClockSkewSeconds: entryRes.verifiedClockSkewSeconds,
                nowLocalEpochSeconds: Date().timeIntervalSince1970,
                fallbackClockSkewSeconds: fallbackSkew
            )
            let clockSkew = resolvedClock.clockSkew
            let serverNow = resolvedClock.serverNow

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

    // MARK: - Cached Profile Re-Evaluation & Post-Reconciliation Trap Scoring

    /// Re-evaluates cached candles off `@MainActor` when strategy toggles or Order Flow settings change,
    /// using cached positioning snapshots, real clock skew, and freshly refreshed crypto order flow.
    public func reevaluateCachedAssets(
        activeAssets: [AssetDescriptor],
        entryTF: Timeframe,
        htfTF: Timeframe,
        orderFlowOn: Bool,
        engineConfig: EngineConfig,
        calendarEvents: [EconomicEvent],
        breakingNews: [BreakingNewsItem],
        fearGreed: FearGreedSnapshot?,
        fallbackEntryBySymbol: [String: [Candle]],
        fallbackProviderBySymbol: [String: String],
        cache: MarketDataCacheAndReplayService,
        macroNews: MacroNewsCoordinator
    ) async -> (signals: [TradeSignal], evaluatedSymbols: Set<String>) {
        let clockSkew = await http.estimatedClockSkewSeconds()
        let nowEpoch = Date().timeIntervalSince1970 + clockSkew
        let posMap = await macroNews.allCachedPositioning()

        var entryBySym = await cache.candlesBySymbol(for: entryTF)
        for (sym, bars) in fallbackEntryBySymbol where !bars.isEmpty && entryBySym[sym] == nil {
            entryBySym[sym] = bars
        }
        let htfBySym = await cache.candlesBySymbol(for: htfTF)
        var providerBySym = await cache.providersBySymbol(for: entryTF)
        for (sym, prov) in fallbackProviderBySymbol where providerBySym[sym] == nil {
            providerBySym[sym] = prov
        }

        var ofBySym = await cache.allOrderFlow()
        if orderFlowOn {
            for asset in activeAssets where asset.marketClass == .crypto && entryBySym[asset.symbol] != nil {
                if Task.isCancelled { return ([], []) }
                let existingAge = ofBySym[asset.symbol].map { nowEpoch - $0.timestampEpochSeconds } ?? 999
                if existingAge > 15.0,
                   let fresh = await orderFlowAdapter.fetchSnapshot(symbol: asset.symbol, assetClass: .crypto) {
                    ofBySym[asset.symbol] = fresh
                    await cache.storeOrderFlow(fresh, for: asset.symbol)
                }
            }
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
                guard let entryBars = entrySnap[asset.symbol], entryBars.count >= CandleHygieneEngine.minimumRequiredBars else { continue }
                evalSyms.insert(asset.symbol)
                let htfBars = (htfSnap[asset.symbol] ?? []).filter { $0.isClosed && $0.closeTimeEpochSeconds <= nowEpoch }
                let provider = provSnap[asset.symbol] ?? "Cached Feed"
                let cryptoOF = (orderFlowOn && asset.marketClass == .crypto) ? ofSnap[asset.symbol] : nil
                let fg = (asset.marketClass == .crypto) ? fearGreed : nil

                var positioning: PositioningAssessment? = nil
                if let cachedPos = posMap[asset.symbol] {
                    if asset.marketClass == .crypto, let okx = cachedPos.okx, engineConfig.enabledStrategies.contains(.positioningOkx) {
                        positioning = PositioningAnalyzer.analyzeOKX(snapshot: okx, candles: entryBars, timeframe: entryTF, isLiveEvaluation: true)
                    }
                    let isOKXNeutral = positioning.map { $0.proDirection == .neutral && $0.retailCrowdDirection == .neutral } ?? true
                    if isOKXNeutral, !cachedPos.cot.isEmpty, engineConfig.enabledStrategies.contains(.positioningCot),
                       let cot = PositioningAnalyzer.analyzeCFTCCOT(records: cachedPos.cot, asOfEpochSeconds: nowEpoch) {
                        positioning = cot
                    }
                }

                if let sig = SignalEngine.evaluateSanitized(
                    asset: asset,
                    entryCandles: entryBars,
                    htfCandles: htfBars,
                    timeframe: entryTF,
                    htfTimeframe: htfTF,
                    positioning: positioning,
                    calendarEvents: calendarEvents,
                    breakingNews: breakingNews,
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
        return await withTaskCancellationHandler {
            await evalTask.value
        } onCancel: {
            evalTask.cancel()
        }
    }

    /// Evaluates post-trap respect strictly AFTER journal reconciliation so same-scan TP1 hits credit `.respected` immediately.
    public nonisolated static func buildTrapLogUpsertInputs(
        trapRecords: [ScannedTrapRecord],
        journalEntries: [TrackedJournalTrade]
    ) -> [TrapLogUpsertInput] {
        let tp1HitTrapKeys = Set(
            journalEntries
                .filter { $0.section == .trapAlerts && ($0.status == .winTP1 || $0.status == .winTP2 || $0.status == .winTrackingTP2) }
                .compactMap(\.trapKey)
        )
        return trapRecords.map { rec in
            let respect = TrapEvaluationHelper.evaluateTrapRespect(
                trap: rec.trap,
                subsequentClosedCandles: rec.candles,
                atrReference: rec.atrApprox,
                linkedTP1Hit: tp1HitTrapKeys.contains(rec.trapKey)
            )
            return TrapLogUpsertInput(
                trap: rec.trap,
                timeframe: rec.timeframe,
                positioningContext: rec.positioningContext,
                candles: rec.candles,
                postTrapOutcome: respect
            )
        }
    }
}
