import Foundation
import os
import XCTest
@testable import Confluence
import SignalEngine

// MARK: - Swift 6 Strict-Concurrency HTTP Stub

private final class Sprint5StubHTTPTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> HTTPResponseData

    private let lock = OSAllocatedUnfairLock(initialState: [URLRequest]())
    private let handler: Handler
    private let skew: TimeInterval

    init(clockSkew: TimeInterval = 0.0, handler: @escaping Handler) {
        self.skew = clockSkew
        self.handler = handler
    }

    var recordedRequests: [URLRequest] {
        lock.withLock { $0 }
    }

    func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
        lock.withLock { $0.append(request) }
        return try handler(request)
    }

    func estimatedClockSkewSeconds() async -> TimeInterval {
        skew
    }
}

final class Sprint5DataAndServicesTests: XCTestCase {

    // MARK: - Test Fixtures

    private func makePsychologyReport() -> PsychologyReport {
        PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: PositioningProvenance.okxFundingOI.rawValue,
            whatHappened: "Sweep reclaimed into institutional demand",
            beginnerPsychology: "Wait for closed-candle confirmation",
            proPsychology: "Absorption confirmed at demand",
            behavioralBadges: [],
            evidence: []
        )
    }

    private func makeLevels(entry: Double = 100.0) -> TradeLevels {
        TradeLevels(
            entryLow: entry * 0.998,
            entryHigh: entry * 1.002,
            entryMid: entry,
            stopLoss: entry * 0.98,
            tp1: entry * 1.04,
            tp2: entry * 1.06,
            riskPercent: 2.0,
            reward1Percent: 4.0,
            reward2Percent: 6.0,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.0,
            isTP2Enabled: true
        )
    }

    private func makeCandles(
        count: Int = 50,
        startEpoch: TimeInterval = 1_760_000_000,
        timeframe: Timeframe = .h1,
        basePrice: Double = 100.0
    ) -> [Candle] {
        var bars: [Candle] = []
        bars.reserveCapacity(count)
        for i in 0..<count {
            let openTs = startEpoch + Double(i) * timeframe.seconds
            let closeTs = openTs + timeframe.seconds
            let drift = Double(i) * 0.25
            let o = basePrice + drift
            let c = o + (i % 3 == 0 ? -0.15 : 0.35)
            let h = max(o, c) + 0.45
            let l = min(o, c) - 0.35
            bars.append(Candle(
                openTimeEpochSeconds: openTs,
                closeTimeEpochSeconds: closeTs,
                open: o,
                high: h,
                low: l,
                close: c,
                volume: 1_200.0 + Double(i) * 10.0,
                isClosed: true
            ))
        }
        return bars
    }

    private func makeSignal(
        fingerprint: String,
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        barClose: TimeInterval = 1_760_180_000,
        candles: [Candle] = []
    ) -> TradeSignal {
        let contrib = StrategyContribution(
            id: StrategyID.ictBos.rawValue,
            name: StrategyID.ictBos.displayName,
            group: .ictSmc,
            direction: direction,
            weight: 18.0,
            historicalWinRate: 0.62,
            detail: "Causal BOS confirmed"
        )
        return TradeSignal(
            id: fingerprint,
            fingerprint: fingerprint,
            symbol: symbol,
            displayName: symbol,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: .h4,
            category: category,
            direction: direction,
            trapDirection: category == .trapAlert ? .bearTrap : nil,
            tier: category == .trapAlert ? .trapWarning : .highConviction,
            confidencePercent: 82.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: barClose,
            barCloseEpochSeconds: barClose,
            levels: makeLevels(),
            alignedStrategies: [contrib],
            rejectionReasons: [],
            psychologyReport: makePsychologyReport(),
            recentCandles: candles,
            dataProvider: "Binance Vision",
            matchedStrategyIDs: [.ictBos]
        )
    }

    private func makeOutcome(
        id: String,
        symbol: String = "BTC/USDT",
        status: SignalOutcomeStatus,
        rMultiple: Double,
        entryClose: TimeInterval = 1_760_180_000,
        filledAt: TimeInterval? = 1_760_183_600,
        resolvedAt: TimeInterval? = 1_760_190_800
    ) -> SignalOutcomeRecord {
        SignalOutcomeRecord(
            signalId: id,
            symbol: symbol,
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.82,
            status: status,
            netReturnPercent: rMultiple * 2.0,
            rMultiple: rMultiple,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: resolvedAt,
            regime: .trending,
            killzone: .newYork,
            timeframe: .h1,
            dataProvider: "Binance Vision",
            riskRewardRatio: 2.0,
            entryBarCloseEpochSeconds: entryClose,
            lifecycleStatus: .filled,
            filledAtEpochSeconds: filledAt,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
    }

    private func makeTrackedTrade(
        id: String,
        symbol: String = "BTC/USDT",
        status: JournalTradeStatus,
        isWinLocked: Bool,
        barOpen: TimeInterval = 1_760_176_400,
        filledAt: TimeInterval? = 1_760_183_600,
        tp1HitAt: TimeInterval? = 1_760_187_200,
        closedAt: TimeInterval? = 1_760_190_800
    ) -> TrackedJournalTrade {
        TrackedJournalTrade(
            id: id,
            symbol: symbol,
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: status,
            score: 82.0,
            signalBarTimestamp: barOpen,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: filledAt != nil ? 100.0 : nil,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 106.0,
            isTP2Enabled: true,
            currentPrice: 106.0,
            livePnLPercent: 6.0,
            liveRMultiple: 3.0,
            realizedR: status == .loss ? -1.0 : 3.0,
            isWinLocked: isWinLocked,
            createdAt: barOpen + 3_600,
            filledAt: filledAt,
            tp1HitAt: tp1HitAt,
            closedAt: closedAt,
            lastEvaluatedAt: closedAt ?? (barOpen + 7_200),
            matchedStrategyIDs: [StrategyID.ictBos.rawValue]
        )
    }

    // MARK: - 1. Backup Dry-Run Preview (Zero Mutation + Exact Monotonic Parity + Tamper Reject)

    @MainActor
    func testBackupRestorePreviewDryRunZeroMutationsAndExactMonotonicDiff() async throws {
        let localStore = ConfluenceDataStore(inMemory: true)
        let (localSettings, localDefaults, localSuite) = makeIsolatedSettingsStore()
        defer { localDefaults.removePersistentDomain(forName: localSuite) }

        let sigA = makeSignal(fingerprint: "fp-s5-a", symbol: "BTC/USDT", barClose: 1_760_180_000)
        let sigB = makeSignal(fingerprint: "fp-s5-b", symbol: "ETH/USDT", barClose: 1_760_183_600)

        // Seed local store with higher-precedence terminal state for A
        localStore.upsertSignal(sigA)
        localStore.updateOutcome(makeOutcome(id: sigA.fingerprint, status: .hitTP2, rMultiple: 3.0))
        _ = localStore.upsertTrackedJournalEntriesDetailed([
            makeTrackedTrade(id: sigA.fingerprint, status: .winTP2, isWinLocked: true)
        ])
        let trapKeyA = "BTC/USDT|1h|Bull Trap|1760180000"
        let localTrapA = TrapLogSnapshot(
            trapKey: trapKeyA,
            symbol: "BTC/USDT",
            timeframe: .h1,
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            priceLevel: 100.0,
            positioningContext: "OKX Funding 0.01%",
            triggeredAt: Date(timeIntervalSince1970: 1_760_180_000),
            currentState: .invalid,
            postTrapOutcome: .invalidated,
            isBackfilled: false
        )
        localStore.upsertTrapLogSnapshot(localTrapA, mergeMode: false)

        // Build incoming archive with:
        // - sigA (update) + sigB (add)
        // - downgraded outcome for sigA (.hitTP1 vs local .hitTP2 -> skipped) + new outcome for sigB
        // - downgraded journal for sigA (.loss vs local locked win -> skipped) + new journal for sigB
        // - downgraded trapA (.respected vs local .invalidated -> skipped) + new trapB
        // - modified settings payload
        var archiveSettings = localSettings.payload
        archiveSettings.entryTimeframe = .m15
        archiveSettings.minimumConfidencePercent = 80.0
        archiveSettings.isOrderFlowEnabled = true

        let downgradedTrapA = TrapLogSnapshot(
            trapKey: trapKeyA,
            symbol: "BTC/USDT",
            timeframe: .h1,
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            priceLevel: 100.0,
            positioningContext: "OKX Funding 0.01%",
            triggeredAt: Date(timeIntervalSince1970: 1_760_180_000),
            currentState: .returned,
            postTrapOutcome: .respected,
            isBackfilled: false
        )
        let newTrapB = TrapLogSnapshot(
            trapKey: "ETH/USDT|1h|Bear Trap|1760183600",
            symbol: "ETH/USDT",
            timeframe: .h1,
            direction: .bearTrap,
            triggerKind: .oslerRoundNumberSweep,
            priceLevel: 3_000.0,
            positioningContext: "Bybit Funding -0.01%",
            triggeredAt: Date(timeIntervalSince1970: 1_760_183_600),
            currentState: .active,
            postTrapOutcome: .pending,
            isBackfilled: false
        )

        let rawArchive = ConfluenceBackupArchive(
            schemaVersion: ConfluenceBackupArchive.currentSchemaVersion,
            exportedAtISO8601: "2026-12-16T12:00:00Z",
            appBundleId: "com.bilal.confluence",
            appVersion: "2.3.0",
            settings: archiveSettings,
            signals: [sigA, sigB],
            outcomes: [
                makeOutcome(id: sigA.fingerprint, status: .hitTP1, rMultiple: 2.0),
                makeOutcome(id: sigB.fingerprint, symbol: "ETH/USDT", status: .hitTP1, rMultiple: 2.0)
            ],
            tradeLedger: [],
            journalEntries: [],
            trackedJournalEntries: [
                makeTrackedTrade(id: sigA.fingerprint, status: .loss, isWinLocked: false, tp1HitAt: nil),
                makeTrackedTrade(id: sigB.fingerprint, symbol: "ETH/USDT", status: .winTP1, isWinLocked: true)
            ],
            tvLastChartURL: "https://www.tradingview.com/chart/?symbol=BINANCE:BTCUSDT",
            trapLogs: [downgradedTrapA, newTrapB],
            integritySHA256: nil
        )
        let archiveData = try BackupArchiveService.encodeRedactedArchiveData(rawArchive)

        // Snapshot local state before dry-run preview
        let preSignals = localStore.fetchAllSignals(includeDismissed: true).count
        let preOutcomes = localStore.fetchOutcomeRecords().count
        let preJournal = localStore.loadTrackedJournalEntries().count
        let preTraps = localStore.fetchTrapLogs(limit: 0).count
        let preSettings = localSettings.payload

        // Execute sync & async previews in .merge mode
        let syncPreview = try BackupArchiveService.previewRestore(
            from: archiveData,
            mode: .merge,
            localSettings: localSettings.payload,
            dataStore: localStore,
            restoreSettingsInMerge: false
        )
        let asyncPreview = try await BackupArchiveService.previewRestoreAsync(
            from: archiveData,
            mode: .merge,
            localSettings: localSettings.payload,
            dataStore: localStore,
            restoreSettingsInMerge: false
        )
        XCTAssertEqual(syncPreview, asyncPreview)
        XCTAssertEqual(asyncPreview.archiveSchemaVersion, 3)
        XCTAssertTrue(asyncPreview.integrityVerified)
        XCTAssertFalse(asyncPreview.isLegacyUnverifiedSchema)
        XCTAssertTrue(asyncPreview.archiveHasValidTVChartURL)
        XCTAssertEqual(asyncPreview.signalsToAdd, 1)
        XCTAssertEqual(asyncPreview.signalsToUpdate, 1)
        XCTAssertEqual(asyncPreview.outcomesToImport, 1)
        XCTAssertEqual(asyncPreview.outcomesSkippedByMonotonicGuard, 1)
        XCTAssertEqual(asyncPreview.journalEntriesToImport, 1)
        XCTAssertEqual(asyncPreview.journalEntriesSkipped, 1)
        XCTAssertEqual(asyncPreview.trapLogsToImport, 1)
        XCTAssertEqual(asyncPreview.trapLogsSkipped, 1)
        XCTAssertFalse(asyncPreview.willOverwriteLocalData)
        XCTAssertFalse(asyncPreview.willRestoreSettings)
        XCTAssertFalse(asyncPreview.settingsDiffSummary.isEmpty)

        // Verify .replace preview flags destructive overwrite & imports all valid rows
        let replacePreview = try await BackupArchiveService.previewRestoreAsync(
            from: archiveData,
            mode: .replace,
            localSettings: localSettings.payload,
            dataStore: localStore
        )
        XCTAssertTrue(replacePreview.willOverwriteLocalData)
        XCTAssertTrue(replacePreview.willRestoreSettings)
        XCTAssertEqual(replacePreview.outcomesToImport, 2)
        XCTAssertEqual(replacePreview.outcomesSkippedByMonotonicGuard, 0)
        XCTAssertEqual(replacePreview.trapLogsToImport, 2)
        XCTAssertEqual(replacePreview.trapLogsSkipped, 0)

        // Verify ZERO mutations occurred during preview
        XCTAssertEqual(localStore.fetchAllSignals(includeDismissed: true).count, preSignals)
        XCTAssertEqual(localStore.fetchOutcomeRecords().count, preOutcomes)
        XCTAssertEqual(localStore.loadTrackedJournalEntries().count, preJournal)
        XCTAssertEqual(localStore.fetchTrapLogs(limit: 0).count, preTraps)
        XCTAssertEqual(localSettings.payload, preSettings)

        // Tampered SHA-256 must fail validation before returning any preview
        let tamperedStr = String(decoding: archiveData, as: UTF8.self)
            .replacingOccurrences(of: "2.3.0", with: "9.9.9")
        XCTAssertThrowsError(
            try BackupArchiveService.previewRestore(
                from: Data(tamperedStr.utf8),
                mode: .merge,
                localSettings: localSettings.payload,
                dataStore: localStore
            )
        )

        // Verify actual merge restore matches preview counts 1:1
        let summary = try await BackupArchiveService.restoreArchiveAsync(
            from: archiveData,
            mode: .merge,
            settingsStore: localSettings,
            dataStore: localStore,
            restoreSettingsInMerge: false
        )
        XCTAssertEqual(summary.outcomesImported, asyncPreview.outcomesToImport)
        XCTAssertEqual(summary.journalImported, asyncPreview.journalEntriesToImport)
        XCTAssertEqual(summary.trapLogsImported, asyncPreview.trapLogsToImport)
        XCTAssertEqual(localSettings.payload, preSettings, "Merge with restoreSettingsInMerge=false must keep local settings")
    }

    // MARK: - 2. Multi-Venue Crypto Positioning Router, 403/451 Cooldown & OKX Top-Trader Ratio

    func testCryptoPositioningRouterFailoverGeoblockCooldownAndOKXTopTraderRatio() async throws {
        guard let btc = WatchlistDefaults.descriptor(for: "BTC/USDT") else {
            XCTFail("Missing BTC/USDT descriptor")
            return
        }

        // 2a. Verify OKXPositioningAdapter.fetchSnapshot stays strictly 4 requests + separate cached top-trader ratio
        let okxStub = Sprint5StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("long-short-account-ratio-contract-top-trader") {
                XCTAssertTrue(url.contains("period=1Dutc"), "Top-trader ratio must normalize 1D -> 1Dutc")
                let body = #"{"code":"0","data":[["1783296000000","1.62"],["1783209600000","1.40"]]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 12)
            }
            if url.contains("funding-rate-history") {
                let body = #"{"code":"0","data":[{"fundingTime":"1783296000000","fundingRate":"0.0001","realizedRate":"0.0001"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 12)
            }
            if url.contains("public/funding-rate") {
                let body = #"{"code":"0","data":[{"fundingRate":"0.0002","nextFundingTime":"1783324800000"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 12)
            }
            if url.contains("public/open-interest") {
                let body = #"{"code":"0","data":[{"oiUsd":"3000000000"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 12)
            }
            if url.contains("open-interest-history") {
                let body = #"{"code":"0","data":[["1783296000000","50000","500","3000000000"]]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 12)
            }
            throw NetworkAdapterError.invalidURL(url)
        }
        let okxAdapter = OKXPositioningAdapter(http: okxStub)
        _ = try await okxAdapter.fetchSnapshot(instId: "BTC-USDT-SWAP", period: "1D")
        XCTAssertEqual(okxStub.recordedRequests.count, 4, "OKXPositioningAdapter.fetchSnapshot must stay strictly 4 requests")

        let topRatio = await okxAdapter.fetchTopTraderLongShortRatio(instId: "BTC-USDT-SWAP", period: "1D")
        XCTAssertEqual(topRatio ?? -1, 1.62, accuracy: 1e-6)
        let reqCountAfterRatio = okxStub.recordedRequests.count
        XCTAssertEqual(reqCountAfterRatio, 5)
        let cachedRatio = await okxAdapter.fetchTopTraderLongShortRatio(instId: "BTC-USDT-SWAP", period: "1D")
        XCTAssertEqual(cachedRatio ?? -1, 1.62, accuracy: 1e-6)
        XCTAssertEqual(okxStub.recordedRequests.count, reqCountAfterRatio, "Top-trader ratio must hit 300s cache")

        // 2b. OKX 403 geoblock -> failover to Bybit + 30m cooldown skipping OKX on subsequent call
        let nowBox = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_783_300_000))
        let failoverStub = Sprint5StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("okx.com") {
                throw NetworkAdapterError.httpStatus(403, "Geoblocked")
            }
            if url.contains("api.bybit.com/v5/market/tickers") {
                let body = #"{"retCode":0,"result":{"list":[{"fundingRate":"0.00031","nextFundingTime":"1783324800000","openInterestValue":"2850000000","markPrice":"85000"}]}}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 18)
            }
            if url.contains("api.bybit.com/v5/market/funding/history") {
                let body = #"{"retCode":0,"result":{"list":[{"fundingRate":"0.00028","fundingRateTimestamp":"1783296000000"}]}}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 18)
            }
            if url.contains("api.bybit.com/v5/market/open-interest") {
                let body = #"{"retCode":0,"result":{"list":[{"openInterest":"33500","timestamp":"1783296000000"}]}}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 18)
            }
            if url.contains("api.bybit.com/v5/market/account-ratio") {
                let body = #"{"retCode":0,"result":{"list":[{"buyRatio":"0.60","sellRatio":"0.40","timestamp":"1783296000000"}]}}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 18)
            }
            throw NetworkAdapterError.invalidURL(url)
        }
        let router = CryptoPositioningRouter(http: failoverStub, nowProvider: { nowBox.withLock { $0 } })
        let res1 = try await router.fetchSnapshot(asset: btc, timeframe: .h1, preference: .auto)
        XCTAssertEqual(res1.venue, .bybit)
        XCTAssertTrue(res1.didFallback)
        XCTAssertEqual(res1.snapshot.venueName, "Bybit")
        XCTAssertEqual(res1.snapshot.currentFundingRate, 0.00031, accuracy: 1e-9)
        XCTAssertEqual(res1.snapshot.topTraderLongShortRatio ?? -1, 1.5, accuracy: 1e-6)
        let okxInCooldown = await router.isVenueInCooldown(.okx)
        XCTAssertTrue(okxInCooldown)

        let okxReqsBeforeSecond = failoverStub.recordedRequests.filter { ($0.url?.host ?? "").contains("okx.com") }.count
        // Advance 10 minutes (still inside 30-min geoblock cooldown) and request ETH/USDT
        nowBox.withLock { $0 = $0.addingTimeInterval(600) }
        guard let eth = WatchlistDefaults.descriptor(for: "ETH/USDT") else {
            XCTFail("Missing ETH/USDT descriptor")
            return
        }
        let res2 = try await router.fetchSnapshot(asset: eth, timeframe: .h1, preference: .auto)
        XCTAssertEqual(res2.venue, .bybit)
        let okxReqsAfterSecond = failoverStub.recordedRequests.filter { ($0.url?.host ?? "").contains("okx.com") }.count
        XCTAssertEqual(okxReqsAfterSecond, okxReqsBeforeSecond, "Geoblocked OKX must receive 0 requests during 30-min cooldown")

        // 2c. OKX 403 + Bybit 451 -> failover to Binance Futures + preference ordering verification
        XCTAssertEqual(
            CryptoPositioningRouter.venueOrder(for: .binanceVision),
            [.binanceFutures, .okx, .bybit]
        )
        let binanceStub = Sprint5StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("okx.com") { throw NetworkAdapterError.httpStatus(403, "Geoblocked") }
            if url.contains("bybit.com") { throw NetworkAdapterError.httpStatus(451, "Unavailable For Legal Reasons") }
            if url.contains("fapi.binance.com/fapi/v1/premiumIndex") {
                let body = #"{"lastFundingRate":"0.00018","nextFundingTime":1783324800000,"markPrice":"84000.0"}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 14)
            }
            if url.contains("fapi.binance.com/fapi/v1/fundingRate") {
                let body = #"[{"fundingTime":1783296000000,"fundingRate":"0.00015"}]"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 14)
            }
            if url.contains("fapi.binance.com/fapi/v1/openInterest") {
                let body = #"{"openInterest":"42000.0"}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 14)
            }
            if url.contains("fapi.binance.com/futures/data/openInterestHist") {
                let body = #"[{"sumOpenInterest":"42000.0","sumOpenInterestValue":"3528000000.0","timestamp":1783296000000}]"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 14)
            }
            if url.contains("fapi.binance.com/futures/data/topLongShortPositionRatio") {
                let body = #"[{"longShortRatio":"1.85","timestamp":1783296000000}]"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 14)
            }
            throw NetworkAdapterError.invalidURL(url)
        }
        let binanceRouter = CryptoPositioningRouter(http: binanceStub)
        let res3 = try await binanceRouter.fetchSnapshot(asset: btc, timeframe: .h1, preference: .auto)
        XCTAssertEqual(res3.venue, .binanceFutures)
        XCTAssertTrue(res3.didFallback)
        XCTAssertEqual(res3.snapshot.venueName, "Binance Futures")
        XCTAssertEqual(res3.snapshot.topTraderLongShortRatio ?? -1, 1.85, accuracy: 1e-6)
        XCTAssertEqual(res3.snapshot.liveOpenInterestUSD ?? -1, 42_000.0 * 84_000.0, accuracy: 1.0)
    }

    // MARK: - 3. biquote.io-Only Post-Release Actuals Polling Booster & 8-Poll Cap

    func testBiquoteOnlyReleasePollingBoosterAndZeroForexFactoryCalls() async {
        let releaseEpoch: TimeInterval = 1_783_300_000
        let biquoteEvent = EconomicEvent(
            semanticKey: "US|cpi|us_cpi_y_y|\(Int(releaseEpoch / 60.0))",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: nil,
            forecast: 3.1,
            previous: 3.2,
            supportsActualRelease: true
        )
        let ffEvent = EconomicEvent(
            semanticKey: "US|cpi|ff_cpi|\(Int(releaseEpoch / 60.0))",
            source: .forexFactory,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: nil,
            forecast: 3.1,
            previous: 3.2,
            supportsActualRelease: false
        )

        // Window math verification
        let wFast = MacroNewsCoordinator.nextReleasePollWindow(events: [biquoteEvent], nowEpochSeconds: releaseEpoch + 45)
        XCTAssertEqual(wFast?.nextPollDelaySeconds, 30.0)
        XCTAssertEqual(wFast?.isActiveReleaseBoost, true)

        let wTail = MacroNewsCoordinator.nextReleasePollWindow(events: [biquoteEvent], nowEpochSeconds: releaseEpoch + 300)
        XCTAssertEqual(wTail?.nextPollDelaySeconds, 60.0)
        XCTAssertEqual(wTail?.isActiveReleaseBoost, true)

        let wPre = MacroNewsCoordinator.nextReleasePollWindow(events: [biquoteEvent], nowEpochSeconds: releaseEpoch - 120)
        XCTAssertEqual(wPre?.isActiveReleaseBoost, false)
        XCTAssertEqual(wPre?.nextPollDelaySeconds ?? -1, 125.0, accuracy: 0.1)

        // Forex Factory, expired > 10m, and already-published events must NEVER trigger booster
        XCTAssertNil(MacroNewsCoordinator.nextReleasePollWindow(events: [ffEvent], nowEpochSeconds: releaseEpoch + 45))
        XCTAssertNil(MacroNewsCoordinator.nextReleasePollWindow(events: [biquoteEvent], nowEpochSeconds: releaseEpoch + 650))

        // Live booster poll cap (max 8 per cluster) + strictly biquote.io-only + actual merge without nil->0 coercion
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("s5-cal-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let publishFlag = OSAllocatedUnfairLock(initialState: false)
        let isoTime = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: releaseEpoch))
        let calStub = Sprint5StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            XCTAssertFalse(url.contains("faireconomy.media"), "Release booster MUST NEVER hit Forex Factory!")
            let published = publishFlag.withLock { $0 }
            let actualField = published ? "3.4" : "null"
            let revisedField = published ? "3.3" : "null"
            let json = """
            [{"id":"ev1","time":"\(isoTime)","countryCode":"US","currency":"USD","name":"US CPI y/y","importance":"high","actual":\(actualField),"forecast":3.1,"previous":3.2,"revisedPrevious":\(revisedField),"timeMode":"exact"}]
            """
            return HTTPResponseData(data: Data(json.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 22)
        }

        let calService = EconomicCalendarService(http: calStub, cacheDirectory: tempDir)
        let dummyHTTP = URLSessionHTTPClient()
        let coord = MacroNewsCoordinator(
            http: dummyHTTP,
            calendarService: calService,
            newsService: BreakingNewsService(http: calStub),
            cryptoRouter: CryptoOHLCVRouter(http: calStub),
            tradFiRouter: TradFiOHLCVRouter(http: calStub),
            okxPositioning: OKXPositioningAdapter(http: calStub),
            cftcCOT: CFTCCOTAdapter(http: calStub),
            orderFlowAdapter: CryptoOrderFlowAdapter(http: calStub),
            geminiClient: GeminiJudgeClient(http: calStub),
            deepseekClient: OpenAICompatibleJudgeClient(provider: .deepseek, http: calStub),
            openRouterClient: OpenAICompatibleJudgeClient(provider: .openrouter, http: calStub)
        )

        // Poll 1: unpublished (actual stays strictly nil, NOT 0)
        let poll1 = await coord.pollForReleaseActualsIfDue(currentEvents: [biquoteEvent], nowEpochSeconds: releaseEpoch + 30)
        XCTAssertNotNil(poll1)
        XCTAssertEqual(poll1?.didPublishNewActual, false)
        XCTAssertNil(poll1?.result.calendarEvents?.first?.actual, "Unpublished actual must stay nil, never 0")

        // Poll 2: actual + revision publish -> didPublishNewActual == true
        publishFlag.withLock { $0 = true }
        let poll2 = await coord.pollForReleaseActualsIfDue(currentEvents: [biquoteEvent], nowEpochSeconds: releaseEpoch + 60)
        XCTAssertNotNil(poll2)
        XCTAssertEqual(poll2?.didPublishNewActual, true)
        XCTAssertEqual(poll2?.result.calendarEvents?.first?.actual ?? -1, 3.4, accuracy: 1e-6)
        XCTAssertEqual(poll2?.result.calendarEvents?.first?.revisedPrevious ?? -1, 3.3, accuracy: 1e-6)

        // Polls 3..8 hit cap, 9th returns nil with zero HTTP requests
        publishFlag.withLock { $0 = false }
        for step in 3...MacroNewsCoordinator.maxPollsPerCluster {
            let res = await coord.pollForReleaseActualsIfDue(
                currentEvents: [biquoteEvent],
                nowEpochSeconds: releaseEpoch + Double(step * 20)
            )
            XCTAssertNotNil(res, "Poll \(step) should execute under 8-poll cap")
        }
        let reqsAtCap = calStub.recordedRequests.count
        let poll9 = await coord.pollForReleaseActualsIfDue(currentEvents: [biquoteEvent], nowEpochSeconds: releaseEpoch + 175)
        XCTAssertNil(poll9, "9th poll for same cluster must be rejected by 8-poll cap")
        XCTAssertEqual(calStub.recordedRequests.count, reqsAtCap)
    }

    // MARK: - 4. LivePrice OKX Parser, Parallel REST Failover, Jittered Backoff & Self-Heal

    func testLivePriceOKXParserParallelRESTFailoverBackoffAndSelfHeal() async {
        // 4a. OKX WS ticker frame parser
        let frame = #"{"arg":{"channel":"tickers","instId":"BTC-USDT"},"data":[{"instId":"BTC-USDT","last":"85000.0","open24h":"80000.0","ts":"1783300000000"}]}"#
        let parsed = OKXLiveStreamParser.parseTickerFrame(frame)
        XCTAssertEqual(parsed?.instId, "BTC-USDT")
        XCTAssertEqual(parsed?.price ?? -1, 85_000.0, accuracy: 1e-6)
        XCTAssertEqual(parsed?.changePercent ?? -1, 6.25, accuracy: 1e-6)
        XCTAssertNil(OKXLiveStreamParser.parseTickerFrame("pong"))
        XCTAssertNil(OKXLiveStreamParser.parseTickerFrame(#"{"arg":{"channel":"tickers"},"data":[{"last":"0"}]}"#))

        // 4b. Jittered backoff bounds
        let lo = LivePriceEngine.jitteredBackoff(baseSeconds: 2.0, attempt: 2, maxSeconds: 30.0, jitterUnit: 0.0)
        let hi = LivePriceEngine.jitteredBackoff(baseSeconds: 2.0, attempt: 2, maxSeconds: 30.0, jitterUnit: 1.0)
        XCTAssertEqual(lo, 6.4, accuracy: 1e-6)
        XCTAssertEqual(hi, 9.6, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(LivePriceEngine.jitteredBackoff(baseSeconds: 2.0, attempt: 10, maxSeconds: 30.0, jitterUnit: 1.0), 30.0)

        // 4c. Parallel Binance -> OKX REST failover
        let receivedQuotes = OSAllocatedUnfairLock(initialState: [LivePriceQuote]())
        let restStub = Sprint5StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("binance.vision") {
                throw NetworkAdapterError.httpStatus(503, "Maintenance")
            }
            if url.contains("okx.com/api/v5/market/ticker") && url.contains("BTC-USDT") {
                let body = #"{"code":"0","data":[{"instId":"BTC-USDT","last":"86250.5","open24h":"85000.0","ts":"1783300000000"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 25)
            }
            if url.contains("okx.com/api/v5/market/ticker") && url.contains("ETH-USDT") {
                let body = #"{"code":"0","data":[{"instId":"ETH-USDT","last":"3120.25","open24h":"3000.0","ts":"1783300000000"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 25)
            }
            throw NetworkAdapterError.invalidURL(url)
        }
        let engine = LivePriceEngine(http: restStub) { quote in
            receivedQuotes.withLock { $0.append(quote) }
        }
        guard let btc = WatchlistDefaults.descriptor(for: "BTC/USDT"),
              let eth = WatchlistDefaults.descriptor(for: "ETH/USDT"),
              let gold = WatchlistDefaults.descriptor(for: "XAU/USD")
        else {
            XCTFail("Missing default watchlist descriptors")
            return
        }
        await engine.pollCryptoOnce(assets: [btc, eth], pollIntervalSeconds: 3)
        let quotes = receivedQuotes.withLock { $0 }
        XCTAssertEqual(quotes.count, 2)
        XCTAssertTrue(quotes.allSatisfy { $0.sourceLabel == "OKX Poll" })
        let tel = await engine.telemetrySnapshot()
        XCTAssertEqual(tel.activeCryptoVenueLabel, "OKX Poll")
        XCTAssertGreaterThanOrEqual(tel.cryptoFailoverCount, 1)

        // 4d. Self-healing forcePollTradFiSymbols inside seedReferenceClose
        await engine.seedReferenceClose(3_000.0, for: gold.symbol)
        let badTick1 = YahooPricingTick(id: "GC=F", price: 5_000.0, timestampEpochSeconds: Date().timeIntervalSince1970)
        let badTick2 = YahooPricingTick(id: "GC=F", price: 5_050.0, timestampEpochSeconds: Date().timeIntervalSince1970 + 1)
        await engine.handleYahooTick(asset: gold, tick: badTick1, allowPollBackup: true)
        await engine.handleYahooTick(asset: gold, tick: badTick2, allowPollBackup: true)
        let forcedBeforeHeal = await engine.isTradFiForcedToPollForTesting(gold.symbol)
        XCTAssertTrue(forcedBeforeHeal)

        await engine.seedReferenceClose(3_015.0, for: gold.symbol)
        let forcedAfterHeal = await engine.isTradFiForcedToPollForTesting(gold.symbol)
        XCTAssertFalse(forcedAfterHeal, "seedReferenceClose must clear forcePollTradFiSymbols for fresh scan self-healing")
    }

    // MARK: - 5. Adaptive Scan Concurrency Budget & Bar-Boundary Secondary TF Fetch

    func testAdaptiveScanConcurrencyBudgetAndBarBoundarySecondaryTFShouldFetch() async {
        let wifi = NetworkPathProfile(isOnline: true, isConstrained: false, isExpensive: false, usesWiFiOrWired: true)
        let cellular = NetworkPathProfile(isOnline: true, isConstrained: false, isExpensive: true, usesWiFiOrWired: false)
        let constrained = NetworkPathProfile(isOnline: true, isConstrained: true, isExpensive: true, usesWiFiOrWired: false)

        XCTAssertEqual(ScanExecutionEngine.resolveConcurrencyBudget(isBackground: false, isLowPowerMode: true, pathProfile: wifi, recentRateLimitCount: 0).maxConcurrentAssets, 1)
        XCTAssertEqual(ScanExecutionEngine.resolveConcurrencyBudget(isBackground: false, isLowPowerMode: false, pathProfile: constrained, recentRateLimitCount: 0).maxConcurrentAssets, 1)
        XCTAssertEqual(ScanExecutionEngine.resolveConcurrencyBudget(isBackground: false, isLowPowerMode: false, pathProfile: wifi, recentRateLimitCount: 2).maxConcurrentAssets, 1)
        XCTAssertEqual(ScanExecutionEngine.resolveConcurrencyBudget(isBackground: true, isLowPowerMode: false, pathProfile: wifi, recentRateLimitCount: 0).maxConcurrentAssets, 2)
        XCTAssertEqual(ScanExecutionEngine.resolveConcurrencyBudget(isBackground: false, isLowPowerMode: false, pathProfile: wifi, recentRateLimitCount: 1).maxConcurrentAssets, 2)
        XCTAssertEqual(ScanExecutionEngine.resolveConcurrencyBudget(isBackground: false, isLowPowerMode: false, pathProfile: wifi, recentRateLimitCount: 0).maxConcurrentAssets, 4)
        XCTAssertEqual(ScanExecutionEngine.resolveConcurrencyBudget(isBackground: false, isLowPowerMode: false, pathProfile: cellular, recentRateLimitCount: 0).maxConcurrentAssets, 3)

        // Bar-boundary-aware secondary TF fetch:
        // Last closed 1H bar closed at 12:00 UTC (1_760_011_200), fetched at 12:55 UTC (+3300s)
        let boundary12: TimeInterval = floor(1_760_011_200.0 / 3_600.0) * 3_600.0
        let cachedBar = Candle(
            openTimeEpochSeconds: boundary12 - 3_600,
            closeTimeEpochSeconds: boundary12,
            open: 100, high: 101, low: 99, close: 100.5, volume: 500, isClosed: true
        )
        // At 12:58 UTC -> no new bar closed -> skip
        XCTAssertFalse(ScanExecutionEngine.shouldFetchSecondaryTimeframe(
            timeframe: .h1,
            cachedBars: [cachedBar],
            lastFetchEpochSeconds: boundary12 + 3_300,
            serverNowEpochSeconds: boundary12 + 3_480
        ))
        // At 13:01 UTC -> 13:00 boundary closed -> fetch IMMEDIATELY (zero 59m lag!)
        XCTAssertTrue(ScanExecutionEngine.shouldFetchSecondaryTimeframe(
            timeframe: .h1,
            cachedBars: [cachedBar],
            lastFetchEpochSeconds: boundary12 + 3_300,
            serverNowEpochSeconds: boundary12 + 3_660
        ))
        // Already retried at 13:00:10 (e.g. TradFi weekend) -> at 13:02 do NOT storm
        XCTAssertFalse(ScanExecutionEngine.shouldFetchSecondaryTimeframe(
            timeframe: .h1,
            cachedBars: [cachedBar],
            lastFetchEpochSeconds: boundary12 + 3_610,
            serverNowEpochSeconds: boundary12 + 3_720
        ))
        // Force fetch always triggers
        XCTAssertTrue(ScanExecutionEngine.shouldFetchSecondaryTimeframe(
            timeframe: .h1,
            cachedBars: [cachedBar],
            lastFetchEpochSeconds: boundary12 + 3_610,
            serverNowEpochSeconds: boundary12 + 3_720,
            forceFetch: true
        ))
    }

    // MARK: - 6. Bounded 96-Entry StrategyChartEvidence LRU Cache & Memory-Pressure Eviction

    func testStrategyEvidenceLRUCacheBoundsAndMemoryPressureEviction() async {
        let http = URLSessionHTTPClient()
        let cache = MarketDataCacheAndReplayService(
            http: http,
            cryptoRouter: CryptoOHLCVRouter(http: http),
            tradFiRouter: TradFiOHLCVRouter(http: http)
        )
        let candles = makeCandles(count: 60)
        let btcSig = makeSignal(fingerprint: "fp-ev-btc", symbol: "BTC/USDT", barClose: candles.last!.closeTimeEpochSeconds, candles: candles)
        let ethSig = makeSignal(fingerprint: "fp-ev-eth", symbol: "ETH/USDT", barClose: candles.last!.closeTimeEpochSeconds, candles: candles)

        let chip = StrategyChipItem(id: StrategyID.ictBos.rawValue, strategyID: .ictBos, shortTitle: "BOS", fullTitle: StrategyID.ictBos.displayName, direction: .long)
        let ev1 = await cache.strategyEvidence(chip: chip, signal: btcSig, chartCandles: candles, chartTimeframe: .h1)
        let ev2 = await cache.strategyEvidence(chip: chip, signal: btcSig, chartCandles: candles, chartTimeframe: .h1)
        XCTAssertNotNil(ev1)
        XCTAssertEqual(ev1, ev2)

        // Fill beyond 96-entry LRU limit and assert hard cap <= 96
        for idx in 0..<110 {
            let sig = makeSignal(fingerprint: "fp-lru-\(idx)", symbol: idx % 2 == 0 ? "BTC/USDT" : "ETH/USDT", barClose: candles.last!.closeTimeEpochSeconds, candles: candles)
            _ = await cache.strategyEvidence(chip: chip, signal: sig, chartCandles: candles, chartTimeframe: .h1)
        }
        let countAtCap = await cache.strategyEvidenceCacheCount()
        XCTAssertEqual(countAtCap, MarketDataCacheAndReplayService.maxStrategyEvidenceEntries)

        // Ensure ethSig is present, then evict non-BTC symbols under memory pressure
        _ = await cache.strategyEvidence(chip: chip, signal: ethSig, chartCandles: candles, chartTimeframe: .h1)
        await cache.trimNonVisibleCaches(keepSymbols: ["BTC/USDT"])
        let ethKey = StrategyEvidenceCacheKey(signalFingerprint: ethSig.fingerprint, chipID: chip.id, chartTimeframe: .h1, chartCandles: candles)
        let evictedEth = await cache.cachedStrategyEvidence(for: ethKey)
        XCTAssertNil(evictedEth, "Non-visible symbols must be evicted from StrategyEvidence LRU cache under memory pressure")
    }

    // MARK: - 7. Persistence Health Telemetry, Diagnostics Snapshot & Smart Quiet-Hours Digest

    @MainActor
    func testPersistenceHealthTelemetryAndSmartQuietHoursDigestOvernightCollapse() async {
        // 7a. Persistence table counts & on-disk storeSizeBytes
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("s5-db-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let storeURL = tempDir.appendingPathComponent("confluence_s5.store")

        let (settings, defaults, suiteName) = makeIsolatedSettingsStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let diskStore = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL, defaults: defaults)
        let sig = makeSignal(fingerprint: "fp-health-1", symbol: "BTC/USDT", barClose: 1_760_180_000)
        diskStore.upsertSignal(sig)
        diskStore.updateOutcome(makeOutcome(id: sig.fingerprint, status: .hitTP1, rMultiple: 2.0))

        let health = await diskStore.persistenceHealthSnapshot()
        XCTAssertFalse(health.isInMemoryFallback)
        XCTAssertGreaterThan(health.storeSizeBytes ?? 0, 0)
        XCTAssertEqual(health.tableCounts?.signals, 1)
        XCTAssertEqual(health.tableCounts?.outcomes, 1)

        // 7b. Coordinator unified RuntimeDiagnosticsHealthSnapshot
        let coordinator = MarketScannerCoordinator(settings: settings, store: diskStore)
        let runtimeHealth = await coordinator.captureDiagnosticsHealthSnapshot()
        XCTAssertEqual(coordinator.latestDiagnosticsHealth, runtimeHealth)
        XCTAssertEqual(runtimeHealth.persistence.tableCounts?.signals, 1)
        XCTAssertGreaterThanOrEqual(runtimeHealth.scanConcurrencyBudget.maxConcurrentAssets, 1)

        // 7c. Smart Quiet-Hours Digest overnight session collapse & zero badge leak
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let quietConfig = QuietHoursConfig(
            enabled: true,
            startHour: 22,
            startMinute: 0,
            endHour: 7,
            endMinute: 0,
            activeWeekdays: Set(1...7)
        )
        let monLate = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 23, minute: 30))!
        let tueEarly = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 2, minute: 15))!
        let tueStillQuiet = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 3, minute: 0))!
        let tueMorning = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 7, minute: 10))!

        let keyMon = NotificationInboxStore.quietWindowSessionKey(for: quietConfig, at: monLate, calendar: utcCal)
        let keyTue = NotificationInboxStore.quietWindowSessionKey(for: quietConfig, at: tueEarly, calendar: utcCal)
        XCTAssertEqual(keyMon, keyTue, "Overnight 22:00-07:00 alerts across midnight must collapse into one session key")
        XCTAssertEqual(keyMon, "2026-12-14|22:00-07:00")

        let inboxStore = ConfluenceDataStore(inMemory: true)
        let diagStore = DiagnosticLogStore(store: inboxStore)
        let inbox = NotificationInboxStore(store: inboxStore, diagnosticLog: diagStore, defaults: defaults)

        var quietPayload = settings.payload
        quietPayload.alertRules.quietHours = quietConfig
        quietPayload.minimumConfidencePercent = 70.0

        // Dispatch 1 strong signal at 23:30 Mon + 1 trap alert at 02:15 Tue inside Quiet Hours
        let strongSig = makeSignal(fingerprint: "fp-qh-strong", symbol: "BTC/USDT", category: .strongSignal, barClose: monLate.timeIntervalSince1970)
        let trapSig = makeSignal(fingerprint: "fp-qh-trap", symbol: "ETH/USDT", category: .trapAlert, barClose: tueEarly.timeIntervalSince1970)

        // Note: dispatchArrivalFeedback uses Calendar.current; test pure buildQuietHoursDigest deterministically with utcCal
        // AND test full store lifecycle with current-calendar active quiet window.
        let records = [
            QuietHoursMutedRecord(
                notificationID: "confluence.signal.\(strongSig.fingerprint)",
                type: .strongSignal,
                title: "LONG BTC/USDT · Score 82",
                symbol: "BTC/USDT",
                confidence: 82.0,
                mutedAtEpochSeconds: monLate.timeIntervalSince1970,
                sessionKey: keyMon
            ),
            QuietHoursMutedRecord(
                notificationID: "confluence.signal.\(trapSig.fingerprint)",
                type: .trapAlert,
                title: "Bear Trap · ETH/USDT",
                symbol: "ETH/USDT",
                confidence: 82.0,
                mutedAtEpochSeconds: tueEarly.timeIntervalSince1970,
                sessionKey: keyTue
            )
        ]

        // Still inside Quiet Hours -> catch-up digest stays hidden
        let whileQuiet = NotificationInboxStore.buildQuietHoursDigest(
            records: records,
            config: quietConfig,
            at: tueStillQuiet,
            calendar: utcCal
        )
        XCTAssertNil(whileQuiet, "Active quiet session must not surface prematurely as a catch-up digest")

        // After Quiet Hours ends -> collapsed overnight catch-up digest surfaces with exact counts
        let morningDigest = NotificationInboxStore.buildQuietHoursDigest(
            records: records,
            config: quietConfig,
            at: tueMorning,
            calendar: utcCal
        )
        XCTAssertNotNil(morningDigest)
        XCTAssertEqual(morningDigest?.sessionKey, "2026-12-14|22:00-07:00")
        XCTAssertEqual(morningDigest?.totalMutedCount, 2)
        XCTAssertEqual(morningDigest?.strongSignalCount, 1)
        XCTAssertEqual(morningDigest?.trapAlertCount, 1)
        XCTAssertEqual(morningDigest?.macroAndNewsCount, 0)
        XCTAssertEqual(morningDigest?.isRead, false)
        XCTAssertEqual(morningDigest?.items.count, 2)

        // Live dispatchArrivalFeedback during an always-on Quiet Hours window (00:00–00:00) -> zero badge leak
        var allDayQuiet = quietPayload
        allDayQuiet.alertRules.quietHours = QuietHoursConfig(
            enabled: true, startHour: 0, startMinute: 0, endHour: 0, endMinute: 0, activeWeekdays: Set(1...7)
        )
        await inbox.dispatchArrivalFeedback(for: strongSig, settings: allDayQuiet, isBackground: false, now: Date())
        XCTAssertEqual(inbox.unreadNotificationCount, 0, "Quiet Hours arrival MUST NEVER increment unread badge")
        XCTAssertEqual(inbox.notifications.count, 1)
        XCTAssertTrue(inbox.notifications.first?.isRead == true)

        // Once Quiet Hours ends (disabled), refresh surfaces the digest and markRead/dismiss keep badge at 0
        var endedQuiet = allDayQuiet.alertRules.quietHours
        endedQuiet.enabled = false
        inbox.refreshQuietHoursDigest(config: endedQuiet)
        XCTAssertEqual(inbox.quietHoursDigest?.totalMutedCount, 1)
        XCTAssertEqual(inbox.quietHoursDigest?.isRead, false)
        inbox.markQuietHoursDigestRead()
        XCTAssertEqual(inbox.quietHoursDigest?.isRead, true)
        XCTAssertEqual(inbox.unreadNotificationCount, 0)
        inbox.dismissQuietHoursDigest()
        XCTAssertNil(inbox.quietHoursDigest)
    }

    // MARK: - 8. Exhausted Release Cluster Exclusion (Concurrent Active & Upcoming Scheduled Clusters)

    func testExhaustedReleaseClusterDoesNotStarveConcurrentOrUpcomingClusters() async throws {
        let releaseEpoch: TimeInterval = 1_783_300_020 // Exact minute boundary (29_721_667 * 60)
        let releaseEpochC: TimeInterval = releaseEpoch + 1_800 // Subsequent release 30m later
        let clusterKeyA = "USD|\(Int(releaseEpoch / 60.0))"
        let clusterKeyB = "EUR|\(Int(releaseEpoch / 60.0))"
        let clusterKeyC = "GBP|\(Int(releaseEpochC / 60.0))"

        let eventA = EconomicEvent(
            semanticKey: "US|cpi|us_cpi_y_y|\(Int(releaseEpoch / 60.0))",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: nil,
            forecast: 3.1,
            previous: 3.2,
            supportsActualRelease: true
        )
        let eventB = EconomicEvent(
            semanticKey: "EU|cpi|eurozone_cpi_y_y|\(Int(releaseEpoch / 60.0))",
            source: .biquote,
            countryCode: "EU",
            currency: "EUR",
            name: "Eurozone CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: nil,
            forecast: 2.4,
            previous: 2.5,
            supportsActualRelease: true
        )
        let eventC = EconomicEvent(
            semanticKey: "GB|cpi|uk_cpi_y_y|\(Int(releaseEpochC / 60.0))",
            source: .biquote,
            countryCode: "GB",
            currency: "GBP",
            name: "UK CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpochC,
            actual: nil,
            forecast: 2.8,
            previous: 2.9,
            supportsActualRelease: true
        )
        let initialEvents = [eventA, eventB, eventC]

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("s5-m1-cal-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let publishBFlag = OSAllocatedUnfairLock(initialState: false)
        let isoFormatter = ISO8601DateFormatter()
        let isoAB = isoFormatter.string(from: Date(timeIntervalSince1970: releaseEpoch))
        let isoC = isoFormatter.string(from: Date(timeIntervalSince1970: releaseEpochC))

        let calStub = Sprint5StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            XCTAssertFalse(url.contains("faireconomy.media"), "Release booster MUST NEVER hit Forex Factory!")
            let eurActual = publishBFlag.withLock { $0 } ? "2.6" : "null"
            let json = """
            [
              {"id":"ev-us","time":"\(isoAB)","countryCode":"US","currency":"USD","name":"US CPI y/y","importance":"high","actual":null,"forecast":3.1,"previous":3.2,"timeMode":"exact"},
              {"id":"ev-eu","time":"\(isoAB)","countryCode":"EU","currency":"EUR","name":"Eurozone CPI y/y","importance":"high","actual":\(eurActual),"forecast":2.4,"previous":2.5,"timeMode":"exact"},
              {"id":"ev-gb","time":"\(isoC)","countryCode":"GB","currency":"GBP","name":"UK CPI y/y","importance":"high","actual":null,"forecast":2.8,"previous":2.9,"timeMode":"exact"}
            ]
            """
            return HTTPResponseData(data: Data(json.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 18)
        }

        let calService = EconomicCalendarService(http: calStub, cacheDirectory: tempDir)
        let dummyHTTP = URLSessionHTTPClient()
        let coord = MacroNewsCoordinator(
            http: dummyHTTP,
            calendarService: calService,
            newsService: BreakingNewsService(http: calStub),
            cryptoRouter: CryptoOHLCVRouter(http: calStub),
            tradFiRouter: TradFiOHLCVRouter(http: calStub),
            okxPositioning: OKXPositioningAdapter(http: calStub),
            cftcCOT: CFTCCOTAdapter(http: calStub),
            orderFlowAdapter: CryptoOrderFlowAdapter(http: calStub),
            geminiClient: GeminiJudgeClient(http: calStub),
            deepseekClient: OpenAICompatibleJudgeClient(provider: .deepseek, http: calStub),
            openRouterClient: OpenAICompatibleJudgeClient(provider: .openrouter, http: calStub)
        )

        // Exhaust all 8 polls on Cluster A (USD) while both USD and EUR remain unpublished at timestamp T
        for step in 1...MacroNewsCoordinator.maxPollsPerCluster {
            let poll = await coord.pollForReleaseActualsIfDue(
                currentEvents: initialEvents,
                nowEpochSeconds: releaseEpoch + Double(step * 30)
            )
            XCTAssertNotNil(poll, "Poll \(step) should execute for Cluster A")
            XCTAssertEqual(poll?.window.clusterKey, clusterKeyA)
            XCTAssertEqual(poll?.didPublishNewActual, false)
        }

        let excludedAfterA = await coord.exhaustedClusterKeys()
        XCTAssertTrue(excludedAfterA.contains(clusterKeyA), "Cluster A must be reported as exhausted after 8 polls")
        XCTAssertFalse(excludedAfterA.contains(clusterKeyB))
        XCTAssertFalse(excludedAfterA.contains(clusterKeyC))

        // Excluding exhausted clusters immediately promotes concurrent active Cluster B (EUR) instead of starving it
        let concurrentWindow = MacroNewsCoordinator.nextReleasePollWindow(
            events: initialEvents,
            nowEpochSeconds: releaseEpoch + 245,
            minimumImportance: .high,
            excludingClusterKeys: excludedAfterA
        )
        XCTAssertEqual(concurrentWindow?.clusterKey, clusterKeyB)
        XCTAssertEqual(concurrentWindow?.isActiveReleaseBoost, true)
        XCTAssertEqual(concurrentWindow?.nextPollDelaySeconds, 60.0)

        // Poll 9 automatically targets Cluster B (EUR) and captures its published actual (USD stays strictly nil)
        publishBFlag.withLock { $0 = true }
        let poll9 = await coord.pollForReleaseActualsIfDue(
            currentEvents: initialEvents,
            nowEpochSeconds: releaseEpoch + 245
        )
        XCTAssertNotNil(poll9, "Poll 9 must immediately advance to concurrent active Cluster B")
        XCTAssertEqual(poll9?.window.clusterKey, clusterKeyB)
        XCTAssertEqual(poll9?.didPublishNewActual, true)

        let updatedEvents = try XCTUnwrap(poll9?.result.calendarEvents)
        let eurUpdated = try XCTUnwrap(updatedEvents.first(where: { $0.currency == "EUR" }))
        let usdUpdated = try XCTUnwrap(updatedEvents.first(where: { $0.currency == "USD" }))
        XCTAssertEqual(eurUpdated.actual ?? -1, 2.6, accuracy: 1e-6)
        XCTAssertNil(usdUpdated.actual, "Unpublished USD actual must stay nil, never coerced to 0")

        // Once Cluster B has published and Cluster A is exhausted, nextReleasePollWindow selects upcoming Cluster C (T + 1800s)
        let excludedAfterB = await coord.exhaustedClusterKeys()
        let upcomingWindow = MacroNewsCoordinator.nextReleasePollWindow(
            events: updatedEvents,
            nowEpochSeconds: releaseEpoch + 245,
            minimumImportance: .high,
            excludingClusterKeys: excludedAfterB
        )
        XCTAssertEqual(upcomingWindow?.clusterKey, clusterKeyC)
        XCTAssertEqual(upcomingWindow?.isActiveReleaseBoost, false)
        XCTAssertEqual(upcomingWindow?.nextPollDelaySeconds ?? -1, 1_560.0, accuracy: 0.1)

        // At T_C + 5s, Cluster C becomes active and polls cleanly
        let poll10 = await coord.pollForReleaseActualsIfDue(
            currentEvents: updatedEvents,
            nowEpochSeconds: releaseEpochC + 5
        )
        XCTAssertNotNil(poll10)
        XCTAssertEqual(poll10?.window.clusterKey, clusterKeyC)
        XCTAssertEqual(poll10?.window.isActiveReleaseBoost, true)
        XCTAssertEqual(poll10?.window.nextPollDelaySeconds, 30.0)

        // Verify exact request count and ZERO Forex Factory calls across the entire multi-cluster lifecycle
        XCTAssertEqual(calStub.recordedRequests.count, 10)
        XCTAssertTrue(
            calStub.recordedRequests.allSatisfy { !($0.url?.absoluteString ?? "").contains("faireconomy.media") },
            "Release booster must stay 100% biquote.io-only with zero Forex Factory calls"
        )
    }

    // MARK: - 9. Anchored-at-Latest Historical Prepend Viewport & Ruler Index Shift

    func testAnchoredViewportShiftPreservesAnchorWhileShiftingPrependedRulerIndices() {
        let baseEpoch: TimeInterval = 1_760_000_000
        let initialBars = makeCandles(count: 120, startEpoch: baseEpoch, timeframe: .h1, basePrice: 100.0)
        let oldFirstEpoch = initialBars.first?.openTimeEpochSeconds

        let olderStartEpoch = baseEpoch - 500.0 * Timeframe.h1.seconds
        let olderBars = makeCandles(count: 500, startEpoch: olderStartEpoch, timeframe: .h1, basePrice: 80.0)
        let mergedBars = olderBars + initialBars
        XCTAssertEqual(mergedBars.count, 620)

        // Start anchored at latest on 120 bars and pinch out to max visible bars (220),
        // keeping isAnchoredAtLatest == true while crossing leftEdgeIndex <= 40.0
        let initialVP = NativeChartHorizontalViewport.initial(totalBars: initialBars.count)
        XCTAssertTrue(initialVP.isAnchoredAtLatest)
        let zoomedOutVP = initialVP.pinched(scale: 0.1, anchorFraction: 0.5, totalBars: initialBars.count)
        XCTAssertTrue(zoomedOutVP.isAnchoredAtLatest)
        XCTAssertEqual(zoomedOutVP.visibleBars, NativeChartHorizontalViewport.maxVisibleBars, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(zoomedOutVP.leftEdgeIndex, 40.0)

        // Place 2-point ruler anchors on bars 100 and 115 before historical prepend
        let ptA = ChartRulerPoint(
            barIndex: 100,
            epochSeconds: initialBars[100].openTimeEpochSeconds,
            price: initialBars[100].close
        )
        let ptB = ChartRulerPoint(
            barIndex: 115,
            epochSeconds: initialBars[115].openTimeEpochSeconds,
            price: initialBars[115].close
        )
        let beforeMeasurement = ChartRulerMeasurement(start: ptA, end: ptB)

        // Verify prepend detection returns exact 500 bars for prepend, and 0 for right-edge append or disjoint swap
        let prepended = SwiftTradingViewAdapterView.prependedBarCount(
            in: mergedBars,
            previousFirstBarEpoch: oldFirstEpoch
        )
        XCTAssertEqual(prepended, 500)

        let appendedBar = makeCandles(
            count: 1,
            startEpoch: baseEpoch + 120.0 * Timeframe.h1.seconds,
            timeframe: .h1,
            basePrice: 130.0
        )
        XCTAssertEqual(
            SwiftTradingViewAdapterView.prependedBarCount(
                in: initialBars + appendedBar,
                previousFirstBarEpoch: oldFirstEpoch
            ),
            0,
            "Right-edge append must never be misidentified as a historical prepend"
        )
        XCTAssertEqual(
            SwiftTradingViewAdapterView.prependedBarCount(
                in: olderBars,
                previousFirstBarEpoch: oldFirstEpoch
            ),
            0,
            "Disjoint older slice missing previousFirstBarEpoch must never trigger index shift"
        )

        // Shift anchored viewport + ruler points by +500
        let shiftedVP = zoomedOutVP.shifted(byPrependedBars: prepended, newTotalBars: mergedBars.count)
        XCTAssertTrue(shiftedVP.isAnchoredAtLatest, "Shifting an anchored viewport must preserve isAnchoredAtLatest == true")
        XCTAssertEqual(shiftedVP.visibleBars, 220.0, accuracy: 1e-6)
        let visibleRange = shiftedVP.visibleBarRange(totalBars: mergedBars.count)
        XCTAssertEqual(visibleRange, 406..<620)

        let shiftedA = SwiftTradingViewAdapterView.shiftedRulerPoint(
            ptA,
            prependedBars: prepended,
            newTotalBars: mergedBars.count
        )
        let shiftedB = SwiftTradingViewAdapterView.shiftedRulerPoint(
            ptB,
            prependedBars: prepended,
            newTotalBars: mergedBars.count
        )
        XCTAssertEqual(shiftedA.barIndex, 600)
        XCTAssertEqual(shiftedB.barIndex, 615)
        XCTAssertTrue(visibleRange.contains(shiftedA.barIndex))
        XCTAssertTrue(visibleRange.contains(shiftedB.barIndex))
        XCTAssertEqual(mergedBars[shiftedA.barIndex].openTimeEpochSeconds, shiftedA.epochSeconds, accuracy: 1e-6)
        XCTAssertEqual(mergedBars[shiftedB.barIndex].openTimeEpochSeconds, shiftedB.epochSeconds, accuracy: 1e-6)

        // Verify screen X-coordinate invariance before vs after prepend
        let xABefore = zoomedOutVP.xPosition(forLogicalIndex: Double(ptA.barIndex) + 0.5, plotWidth: 360.0)
        let xAAfter = shiftedVP.xPosition(forLogicalIndex: Double(shiftedA.barIndex) + 0.5, plotWidth: 360.0)
        XCTAssertEqual(xAAfter, xABefore, accuracy: 1e-6)

        // Verify ChartRulerMeasurement stays 100% invariant across historical prepend shift
        let afterMeasurement = ChartRulerMeasurement(start: shiftedA, end: shiftedB)
        XCTAssertEqual(afterMeasurement.barCount, beforeMeasurement.barCount)
        XCTAssertEqual(afterMeasurement.priceDelta, beforeMeasurement.priceDelta, accuracy: 1e-9)
        XCTAssertEqual(afterMeasurement.percentDelta, beforeMeasurement.percentDelta, accuracy: 1e-9)
        XCTAssertEqual(afterMeasurement.durationSeconds, beforeMeasurement.durationSeconds, accuracy: 1e-9)
        XCTAssertEqual(
            afterMeasurement.rMultiple(entryPrice: 100.0, stopLoss: 98.0, direction: .long) ?? .nan,
            beforeMeasurement.rMultiple(entryPrice: 100.0, stopLoss: 98.0, direction: .long) ?? .nan,
            accuracy: 1e-9
        )
    }
}
