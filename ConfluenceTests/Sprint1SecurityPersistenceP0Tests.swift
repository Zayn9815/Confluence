import Foundation
import CryptoKit
import XCTest
@testable import Confluence
import SignalEngine

final class Sprint1SecurityPersistenceP0Tests: XCTestCase {

    // MARK: - Helpers

    private func makePsychologyReport() -> PsychologyReport {
        PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: PositioningProvenance.cftcCOT.rawValue,
            whatHappened: "Sweep reclaimed into institutional demand",
            beginnerPsychology: "Wait for confirmation",
            proPsychology: "Absorption confirmed",
            behavioralBadges: [],
            evidence: []
        )
    }

    private func makeLevels(
        entryLow: Double = 99.8,
        entryHigh: Double = 100.2,
        entryMid: Double = 100.0,
        stopLoss: Double = 98.0,
        tp1: Double = 104.0,
        tp2: Double = 106.0
    ) -> TradeLevels {
        TradeLevels(
            entryLow: entryLow,
            entryHigh: entryHigh,
            entryMid: entryMid,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            riskPercent: 2.0,
            reward1Percent: 4.0,
            reward2Percent: 6.0,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.0,
            isTP2Enabled: true
        )
    }

    private func makeSignal(
        fingerprint: String,
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        barClose: TimeInterval
    ) -> TradeSignal {
        TradeSignal(
            id: fingerprint,
            fingerprint: fingerprint,
            symbol: symbol,
            displayName: symbol,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 81.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: barClose,
            barCloseEpochSeconds: barClose,
            levels: makeLevels(),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: makePsychologyReport(),
            dataProvider: "Binance Vision"
        )
    }

    // MARK: - P0-07: Soft-Dismiss Preserves Unresolved Signal Outcome Resolution

    @MainActor
    func testP007SoftDismissHidesCardPreservesFlagOnReUpsertAndResolvesOutcome() {
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        let originalPayload = settings.payload
        defer { settings.payload = originalPayload }

        let base: TimeInterval = 1_760_000_000
        let sig = makeSignal(fingerprint: "fp-p007-dismiss", symbol: "BTC/USDT", timeframe: .h1, barClose: base)
        store.upsertSignal(sig)

        let coordinator = MarketScannerCoordinator(settings: settings, store: store)
        XCTAssertEqual(coordinator.signals.count, 1)
        XCTAssertEqual(store.fetchSignals(includeDismissed: false).count, 1)

        // Dismiss the pending card from the feed
        coordinator.deleteSignal(fingerprint: sig.fingerprint)
        XCTAssertTrue(coordinator.signals.isEmpty, "Dismissed card must disappear from UI feed")
        XCTAssertTrue(store.fetchSignals(includeDismissed: false).isEmpty, "Default feed fetch must filter dismissed cards")
        XCTAssertEqual(store.fetchSignals(includeDismissed: true).count, 1, "Dismissed card must remain in SwiftData for outcome resolution")
        XCTAssertTrue(store.fetchDismissedSignalFingerprints().contains(sig.fingerprint))

        // Re-upserting the same signal on a subsequent scan must NEVER resurrect a dismissed card
        store.upsertSignal(sig)
        XCTAssertTrue(store.fetchSignals(includeDismissed: false).isEmpty, "upsertSignal must preserve isDismissedFromFeed == true")
        XCTAssertEqual(store.fetchSignals(includeDismissed: true).count, 1)

        // Explicit unDismiss restores feed visibility, then dismiss again before evaluating outcomes
        store.upsertSignal(sig, unDismiss: true)
        XCTAssertEqual(store.fetchSignals(includeDismissed: false).count, 1)
        coordinator.deleteSignal(fingerprint: sig.fingerprint)
        XCTAssertTrue(store.fetchSignals(includeDismissed: false).isEmpty)

        // Subsequent closed bars: bar1 fills inside [99.8, 100.2] without hitting SL (98.0); bar2 hits TP2 (106.0)
        let bar1 = Candle(
            openTimeEpochSeconds: base,
            closeTimeEpochSeconds: base + 3_600,
            open: 100.0,
            high: 101.2,
            low: 99.6,
            close: 100.9,
            volume: 1_000,
            isClosed: true
        )
        let bar2 = Candle(
            openTimeEpochSeconds: base + 3_600,
            closeTimeEpochSeconds: base + 7_200,
            open: 100.9,
            high: 106.8,
            low: 100.5,
            close: 106.2,
            volume: 1_500,
            isClosed: true
        )

        coordinator.evaluatePersistedOutcomes(
            sanitizedClosedBySymbol: ["BTC/USDT": [bar1, bar2]],
            entryTimeframe: .h1
        )

        let resolvedOutcome = store.fetchOutcomeRecords().first { $0.signalId == sig.fingerprint }
        XCTAssertEqual(resolvedOutcome?.status, .hitTP2, "Dismissed pending signal must still resolve to .hitTP2 in PersistedOutcomeRecord")

        let ledger = store.fetchTradeLedger(limit: 0).first { $0.fingerprint == sig.fingerprint }
        XCTAssertEqual(ledger?.status, .tp2Win, "Dismissed signal's TradeLedgerEntry must advance to .tp2Win")

        XCTAssertNotNil(store.fetchReplayCandles(fingerprint: sig.fingerprint), "Replay candle cache must still populate for dismissed signals")
        XCTAssertNotNil(store.fetchSignalsByFingerprint(limit: 0, includeDismissed: true)[sig.fingerprint])
    }

    // MARK: - P0-11: Independent BTC CME 133741 COT Fallback When OKX Fails or Is Disabled

    private actor MockPositioningHTTP: HTTPTransport {
        var okxRequestCount: Int = 0
        var cftcRequestCount: Int = 0
        let failOKX: Bool

        init(failOKX: Bool) {
            self.failOKX = failOKX
        }

        func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
            let urlStr = request.url?.absoluteString ?? ""
            if urlStr.contains("okx.com") {
                okxRequestCount += 1
                if failOKX {
                    throw NetworkAdapterError.httpStatus(451, "Geoblocked")
                }
            }
            if urlStr.contains("publicreporting.cftc.gov") {
                cftcRequestCount += 1
                if urlStr.contains("gpe5-46if") {
                    let socrataTFF = """
                    [
                      {
                        "cftc_contract_market_code": "133741",
                        "market_and_exchange_names": "BITCOIN - CHICAGO MERCANTILE EXCHANGE",
                        "report_date_as_yyyy_mm_dd": "2026-06-09T00:00:00.000",
                        "open_interest_all": "32000",
                        "asset_mgr_positions_long": "14000",
                        "asset_mgr_positions_short": "2500",
                        "lev_money_positions_long": "8000",
                        "lev_money_positions_short": "4000",
                        "nonrept_positions_long_all": "1800",
                        "nonrept_positions_short_all": "4200"
                      },
                      {
                        "cftc_contract_market_code": "133741",
                        "market_and_exchange_names": "BITCOIN - CHICAGO MERCANTILE EXCHANGE",
                        "report_date_as_yyyy_mm_dd": "2026-06-02T00:00:00.000",
                        "open_interest_all": "30000",
                        "asset_mgr_positions_long": "12000",
                        "asset_mgr_positions_short": "3000",
                        "lev_money_positions_long": "7000",
                        "lev_money_positions_short": "5000",
                        "nonrept_positions_long_all": "2100",
                        "nonrept_positions_short_all": "3900"
                      }
                    ]
                    """
                    return HTTPResponseData(
                        data: Data(socrataTFF.utf8),
                        statusCode: 200,
                        headers: [:],
                        serverDate: Date(),
                        latencyMs: 12.0
                    )
                }
                return HTTPResponseData(
                    data: Data("[]".utf8),
                    statusCode: 200,
                    headers: [:],
                    serverDate: Date(),
                    latencyMs: 10.0
                )
            }
            throw NetworkAdapterError.httpStatus(404, "Unexpected URL \(urlStr)")
        }

        func estimatedClockSkewSeconds() async -> TimeInterval { 0.0 }
    }

    func testP011BitcoinReceivesCME133741COTFallbackWhenOKXFailsOrIsDisabled() async throws {
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        XCTAssertEqual(btc.okxSwapInstId, "BTC-USDT-SWAP")
        XCTAssertEqual(btc.cftcContractCode, "133741")

        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence_p011_cot_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        // Case 1: Both OKX and COT strategies enabled, OKX fails (HTTP 451) -> BTC MUST still receive CME 133741 COT!
        let failingOKXHTTP = MockPositioningHTTP(failOKX: true)
        let okxAdapter = OKXPositioningAdapter(http: failingOKXHTTP)
        let cotAdapter = CFTCCOTAdapter(http: failingOKXHTTP, cacheDirectory: cacheDir)

        let resWhenOKXFails = await MarketScannerCoordinator.fetchPositioningFeeds(
            asset: btc,
            entryTF: .h1,
            positioningOn: true,
            enabledStrategies: [.positioningOkx, .positioningCot],
            okxPositioning: okxAdapter,
            cftcCOT: cotAdapter
        )
        XCTAssertNil(resWhenOKXFails.okx)
        XCTAssertEqual(resWhenOKXFails.cot.count, 2, "BTC/USDT must independently fetch CME 133741 COT even when OKX fails")
        XCTAssertTrue(resWhenOKXFails.cot.allSatisfy { $0.contractCode == "133741" })

        // Case 2: Only COT strategy enabled (OKX disabled) -> zero OKX calls, cold-cache CME 133741 COT still fetched
        let cacheDir2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence_p011_cot_only_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cacheDir2) }

        let cotOnlyHTTP = MockPositioningHTTP(failOKX: true)
        let okxAdapter2 = OKXPositioningAdapter(http: cotOnlyHTTP)
        let cotAdapter2 = CFTCCOTAdapter(http: cotOnlyHTTP, cacheDirectory: cacheDir2)

        let resWhenOKXDisabled = await MarketScannerCoordinator.fetchPositioningFeeds(
            asset: btc,
            entryTF: .h4,
            positioningOn: true,
            enabledStrategies: [.positioningCot],
            okxPositioning: okxAdapter2,
            cftcCOT: cotAdapter2
        )
        let okxCalls = await cotOnlyHTTP.okxRequestCount
        let cftcCalls = await cotOnlyHTTP.cftcRequestCount
        XCTAssertEqual(okxCalls, 0, "OKX must not be queried when .positioningOkx is disabled")
        XCTAssertGreaterThan(cftcCalls, 0, "CFTC COT must be fetched independently when .positioningCot is enabled")
        XCTAssertNil(resWhenOKXDisabled.okx)
        XCTAssertEqual(resWhenOKXDisabled.cot.count, 2)
        XCTAssertTrue(resWhenOKXDisabled.cot.allSatisfy { $0.contractCode == "133741" })
    }

    // MARK: - P0-12: Encrypted TradingView Cookie Vault, Backup Exclusion, Migration, Logout Clear & Domain Guard

    func testP012CookieVaultEncryptionBackupExclusionMigrationClearAndDomainFilter() async throws {
        // 1. Strict TradingView cookie domain guard
        XCTAssertTrue(TradingViewWebSessionManager.isStrictTradingViewCookieDomain("tradingview.com"))
        XCTAssertTrue(TradingViewWebSessionManager.isStrictTradingViewCookieDomain(".tradingview.com"))
        XCTAssertTrue(TradingViewWebSessionManager.isStrictTradingViewCookieDomain("www.tradingview.com"))
        XCTAssertTrue(TradingViewWebSessionManager.isStrictTradingViewCookieDomain(".s3.tradingview.com"))
        XCTAssertFalse(TradingViewWebSessionManager.isStrictTradingViewCookieDomain("evil.com"))
        XCTAssertFalse(TradingViewWebSessionManager.isStrictTradingViewCookieDomain("tradingview.com.evil.com"))
        XCTAssertFalse(TradingViewWebSessionManager.isStrictTradingViewCookieDomain("nottradingview.com"))
        XCTAssertFalse(TradingViewWebSessionManager.isStrictTradingViewCookieDomain("..tradingview.com"))
        XCTAssertFalse(TradingViewWebSessionManager.isStrictTradingViewCookieDomain(""))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence_p012_vault_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let wrongKeyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }

        let vault = CookieVaultStorage(
            directoryURL: tempDir,
            keyDataProvider: { keyData }
        )

        let futureExp = Date().timeIntervalSince1970 + 86_400
        let validDotCookie = PersistedWebCookieRecord(
            name: "sessionid",
            value: "tv_secret_session_value_998877",
            domain: ".tradingview.com",
            path: "/",
            expiresEpochSeconds: futureExp,
            isSecure: true,
            isHTTPOnly: true
        )
        let validWwwCookie = PersistedWebCookieRecord(
            name: "tv_layout",
            value: "layout_abc123",
            domain: "www.tradingview.com",
            path: "/",
            expiresEpochSeconds: futureExp,
            isSecure: true,
            isHTTPOnly: false
        )
        let evilCookie = PersistedWebCookieRecord(
            name: "steal",
            value: "bad",
            domain: "evil.com",
            path: "/",
            expiresEpochSeconds: futureExp
        )
        let spoofCookie = PersistedWebCookieRecord(
            name: "spoof",
            value: "bad",
            domain: "tradingview.com.evil.com",
            path: "/",
            expiresEpochSeconds: futureExp
        )

        // 2. Save -> sealed AES-GCM ciphertext on disk (NOT plaintext), excluded from backup, evil domains stripped
        await vault.save([validDotCookie, validWwwCookie, evilCookie, spoofCookie])

        let rawSealedURL = await vault.sealedVaultURL()
        let sealedURL = try XCTUnwrap(rawSealedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))

        let rawDiskData = try Data(contentsOf: sealedURL)
        let rawText = String(decoding: rawDiskData, as: UTF8.self)
        XCTAssertFalse(rawText.contains("tv_secret_session_value_998877"), "Vault file must be AES-GCM encrypted, never plaintext")
        XCTAssertFalse(rawText.contains("sessionid"), "Vault file must not expose cookie names in plaintext")
        XCTAssertNil(try? JSONDecoder().decode([PersistedWebCookieRecord].self, from: rawDiskData))

        let resourceValues = try sealedURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(resourceValues.isExcludedFromBackup, true, "Sealed cookie vault MUST be excluded from iCloud/Finder backups")

        let loaded = await vault.load()
        XCTAssertEqual(loaded.count, 2, "Only strict TradingView cookies must load back")
        XCTAssertEqual(Set(loaded.map(\.domain)), Set([".tradingview.com", "www.tradingview.com"]))
        XCTAssertNil(evilCookie.toHTTPCookie(nowEpochSeconds: Date().timeIntervalSince1970))
        XCTAssertNil(spoofCookie.toHTTPCookie(nowEpochSeconds: Date().timeIntervalSince1970))

        // Wrong symmetric key must fail decryption safely
        let wrongKeyVault = CookieVaultStorage(directoryURL: tempDir, keyDataProvider: { wrongKeyData })
        let wrongLoaded = await wrongKeyVault.load()
        XCTAssertTrue(wrongLoaded.isEmpty)

        // 3. Logout clear removes sealed vault permanently
        await vault.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedURL.path))
        let afterClear = await vault.load()
        XCTAssertTrue(afterClear.isEmpty)

        // Saving empty array also clears vault
        await vault.save([validDotCookie])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))
        await vault.save([])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedURL.path))

        // 4. One-time migration from legacy plaintext `tv_session_cookies.json` -> encrypted `.sealed` + delete plaintext
        let migrationDir = tempDir.appendingPathComponent("migration", isDirectory: true)
        try FileManager.default.createDirectory(at: migrationDir, withIntermediateDirectories: true)
        let migrationVault = CookieVaultStorage(
            directoryURL: migrationDir,
            keyDataProvider: { keyData }
        )
        let rawLegacyURL = await migrationVault.legacyPlaintextURL()
        let legacyURL = try XCTUnwrap(rawLegacyURL)
        let legacyPlaintext = try JSONEncoder().encode([validDotCookie, evilCookie])
        try legacyPlaintext.write(to: legacyURL, options: .atomic)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path))

        let migrated = await migrationVault.load()
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated.first?.name, "sessionid")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path), "Legacy plaintext tv_session_cookies.json MUST be deleted after migration")

        let rawMigratedSealedURL = await migrationVault.sealedVaultURL()
        let migratedSealedURL = try XCTUnwrap(rawMigratedSealedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: migratedSealedURL.path))
        let migratedResourceValues = try migratedSealedURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(migratedResourceValues.isExcludedFromBackup, true)
    }

    // MARK: - P0-13: CSV Formula Neutralization, Safe Merge, v3 TrapLogs, SHA-256 Integrity & Forced Quarantine

    @MainActor
    func testP013CSVFormulaEscapeMergeSafetyV3TrapLogsIntegrityAndForcedQuarantine() throws {
        // 1. Spreadsheet formula injection neutralization (preserving genuine negative numbers)
        XCTAssertEqual(BackupArchiveService.csvEscape("=1+1"), "'=1+1")
        XCTAssertEqual(BackupArchiveService.csvEscape("=SUM(A1)"), "'=SUM(A1)")
        XCTAssertEqual(BackupArchiveService.csvEscape("+cmd"), "'+cmd")
        XCTAssertEqual(BackupArchiveService.csvEscape("+1+1"), "'+1+1")
        XCTAssertEqual(BackupArchiveService.csvEscape("@SUM(A1)"), "'@SUM(A1)")
        XCTAssertEqual(BackupArchiveService.csvEscape("-1+1"), "'-1+1")
        XCTAssertEqual(BackupArchiveService.csvEscape("-cmd"), "'-cmd")
        XCTAssertEqual(BackupArchiveService.csvEscape("\t=1"), "'\t=1")
        XCTAssertEqual(BackupArchiveService.csvEscape("-1.50"), "-1.50", "Negative finite numbers must NOT be mangled")
        XCTAssertEqual(BackupArchiveService.csvEscape("-42.00"), "-42.00")
        XCTAssertEqual(BackupArchiveService.csvEscape("42.5"), "42.5")

        // 2. Build a v3 backup containing downgraded TP1 rows, different settings, a trap log, and a lookahead trap row
        let base: TimeInterval = 1_760_000_000
        let sourceStore = ConfluenceDataStore(inMemory: true)
        let sourceSettings = AppSettingsStore()
        let savedOriginalSettings = sourceSettings.payload
        let prevQuarantineFlag = UserDefaults.standard.object(forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
        defer {
            sourceSettings.payload = savedOriginalSettings
            if let prev = prevQuarantineFlag {
                UserDefaults.standard.set(prev, forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
            }
        }

        sourceSettings.payload.minimumConfidencePercent = 71.0

        let downgradedOutcome = SignalOutcomeRecord(
            signalId: "fp-tp2-guard",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.84,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 1.5,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 7_200,
            timeframe: .h1,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: base + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
        let downgradedLedger = TradeLedgerSnapshot(
            fingerprint: "fp-tp2-guard",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            direction: .long,
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 98.0,
            tp1: 104.0,
            tp2: 106.0,
            confidencePercent: 84.0,
            regime: .trending,
            killzone: .newYork,
            dataProvider: "Binance Vision",
            alignedStrategyIDs: [StrategyID.ictBos.rawValue],
            status: .tp1Win,
            netRMultiple: 1.5,
            createdAt: Date(timeIntervalSince1970: base),
            exitedAt: Date(timeIntervalSince1970: base + 7_200)
        )
        let downgradedTracked = TrackedJournalTrade(
            id: "tj-tp2-guard",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTP1,
            score: 84.0,
            signalBarTimestamp: base,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 100.0,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 106.0,
            currentPrice: 104.0,
            realizedR: 1.5,
            isWinLocked: true,
            createdAt: base + 3_600,
            filledAt: base + 3_600,
            tp1HitAt: base + 7_200,
            closedAt: base + 7_200
        )
        // Legacy lookahead trap row (createdAt - signalBarTimestamp == 14_400 > 2 * 3_600)
        let lookaheadTrapTrade = TrackedJournalTrade(
            id: "tj-lookahead-backup",
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .short,
            section: .trapAlerts,
            status: .loss,
            score: 68.0,
            signalBarTimestamp: base,
            entryZoneLow: 3_000,
            entryZoneHigh: 3_010,
            entryPrice: 3_005,
            fillPrice: 3_005,
            stopLoss: 3_050,
            target1: 2_915,
            target2: 2_825,
            currentPrice: 3_050,
            realizedR: -1.0,
            createdAt: base + 14_400,
            filledAt: base + 14_400,
            closedAt: base + 14_400
        )
        let sampleTrapLog = TrapLogSnapshot(
            trapKey: "BTC/USDT|1h|BULL TRAP|\(Int(base))",
            symbol: "BTC/USDT",
            timeframe: .h1,
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            priceLevel: 64_000.0,
            positioningContext: "CFTC COT Active",
            triggeredAt: Date(timeIntervalSince1970: base),
            activatedAt: Date(timeIntervalSince1970: base + 3_600),
            returnedAt: Date(timeIntervalSince1970: base + 7_200),
            invalidatedAt: nil,
            currentState: .returned,
            postTrapOutcome: .respected,
            isBackfilled: false
        )

        sourceStore.updateOutcome(downgradedOutcome)
        sourceStore.upsertTradeLedgerSnapshot(downgradedLedger)
        _ = sourceStore.upsertTrackedJournalEntries([downgradedTracked, lookaheadTrapTrade])
        sourceStore.upsertTrapLogSnapshot(sampleTrapLog)

        let archive = BackupArchiveService.buildArchive(
            settings: sourceSettings.payload,
            store: sourceStore,
            appVersion: "3.0.0"
        )
        XCTAssertEqual(archive.schemaVersion, 3)
        XCTAssertEqual(archive.trapLogs.count, 1)

        let encoded = try BackupArchiveService.encodeRedactedArchiveData(archive)
        let decoded = try BackupArchiveService.decodeAndValidateArchive(from: encoded)
        XCTAssertEqual(decoded.schemaVersion, 3)
        XCTAssertEqual(decoded.trapLogs.count, 1)
        XCTAssertEqual(decoded.integritySHA256?.count, 64, "v3 archive must carry a 64-char SHA-256 hex digest")

        // 3. Tampering with payload bytes MUST fail SHA-256 integrity verification
        let encodedText = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        let tamperedText = encodedText.replacingOccurrences(of: "CFTC COT Active", with: "TAMPERED_CONTEXT")
        XCTAssertNotEqual(tamperedText, encodedText)
        XCTAssertThrowsError(
            try BackupArchiveService.decodeAndValidateArchive(from: Data(tamperedText.utf8))
        ) { error in
            guard case BackupArchiveError.integrityCheckFailed = error else {
                XCTFail("Expected BackupArchiveError.integrityCheckFailed, got \(error)")
                return
            }
        }

        // 4. Local store holds superior .hitTP2 / .tp2Win / .winTP2 state and local settings (82.0)
        //    AND already has quarantineMigrationDefaultsKey == true
        UserDefaults.standard.set(true, forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
        let localStore = ConfluenceDataStore(inMemory: true)
        let localSettings = AppSettingsStore()
        localSettings.payload.minimumConfidencePercent = 82.0

        let localTP2Outcome = SignalOutcomeRecord(
            signalId: "fp-tp2-guard",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.84,
            status: .hitTP2,
            netReturnPercent: 4.8,
            rMultiple: 2.5,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 10_800,
            timeframe: .h1,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: base + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
        let localTP2Ledger = TradeLedgerSnapshot(
            fingerprint: "fp-tp2-guard",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            direction: .long,
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 98.0,
            tp1: 104.0,
            tp2: 106.0,
            confidencePercent: 84.0,
            regime: .trending,
            killzone: .newYork,
            dataProvider: "Binance Vision",
            alignedStrategyIDs: [StrategyID.ictBos.rawValue],
            status: .tp2Win,
            netRMultiple: 2.5,
            createdAt: Date(timeIntervalSince1970: base),
            exitedAt: Date(timeIntervalSince1970: base + 10_800)
        )
        let localTP2Tracked = TrackedJournalTrade(
            id: "tj-tp2-guard",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTP2,
            score: 84.0,
            signalBarTimestamp: base,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 100.0,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 106.0,
            currentPrice: 106.0,
            realizedR: 2.5,
            isWinLocked: true,
            createdAt: base + 3_600,
            filledAt: base + 3_600,
            tp1HitAt: base + 7_200,
            closedAt: base + 10_800
        )
        localStore.updateOutcome(localTP2Outcome)
        localStore.upsertTradeLedgerSnapshot(localTP2Ledger)
        _ = localStore.upsertTrackedJournalEntry(localTP2Tracked)

        let mergeSummary = try BackupArchiveService.restoreArchive(
            from: encoded,
            mode: .merge,
            settingsStore: localSettings,
            dataStore: localStore
        )
        XCTAssertEqual(mergeSummary.schemaVersion, 3)
        XCTAssertFalse(mergeSummary.settingsRestored, ".merge must preserve local settings by default")
        XCTAssertEqual(localSettings.payload.minimumConfidencePercent, 82.0, accuracy: 1e-6)
        XCTAssertEqual(mergeSummary.outcomesImported, 0, "Downgraded .hitTP1 outcome must be rejected in .merge")
        XCTAssertEqual(localStore.fetchOutcomeRecords().first { $0.signalId == "fp-tp2-guard" }?.status, .hitTP2)
        XCTAssertEqual(localStore.fetchTradeLedger(limit: 0).first { $0.fingerprint == "fp-tp2-guard" }?.status, .tp2Win)
        XCTAssertEqual(localStore.loadTrackedJournalEntries().first { $0.id == "tj-tp2-guard" }?.status, .winTP2)
        XCTAssertEqual(mergeSummary.trapLogsImported, 1)
        XCTAssertEqual(localStore.fetchTrapLogs(limit: 0).first?.trapKey, sampleTrapLog.trapKey)

        // Forced quarantine audit must flag the restored lookahead trap row despite UserDefaults flag being true
        let restoredLookahead = try XCTUnwrap(localStore.loadTrackedJournalEntries().first { $0.id == "tj-lookahead-backup" })
        XCTAssertTrue(restoredLookahead.isLookaheadQuarantined, "Post-restore forced quarantine audit must flag lookahead trap rows")

        // 5. Backward compatibility: v1 and v2 archives lacking trapLogs and integritySHA256 still decode cleanly
        for legacyVersion in [1, 2] {
            let legacyJSON = """
            {
              "schemaVersion": \(legacyVersion),
              "exportedAtISO8601": "2026-04-01T00:00:00Z",
              "appBundleId": "com.bilal.confluence",
              "appVersion": "1.\(legacyVersion).0",
              "settings": {},
              "signals": [],
              "outcomes": [],
              "tradeLedger": [],
              "journalEntries": []
            }
            """
            let decodedLegacy = try BackupArchiveService.decodeAndValidateArchive(from: Data(legacyJSON.utf8))
            XCTAssertEqual(decodedLegacy.schemaVersion, legacyVersion)
            XCTAssertTrue(decodedLegacy.trapLogs.isEmpty)
            XCTAssertNil(decodedLegacy.integritySHA256)
        }
    }

    // MARK: - P0-01 & P0-10 (Coordinator Wiring): Fresh-Only Live Prices, Display-Only Ticks & Per-Response Clock

    @MainActor
    func testP001CurrentLivePricesMapNeverFallsBackToClosedCandlesAndExcludesOfflineQuotes() {
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        let coordinator = MarketScannerCoordinator(settings: settings, store: store)

        let now: TimeInterval = 1_760_010_000
        let closedBar = Candle(
            openTimeEpochSeconds: now - 3_600,
            closeTimeEpochSeconds: now,
            open: 64_000,
            high: 64_500,
            low: 63_800,
            close: 64_250,
            volume: 500,
            isClosed: true
        )
        coordinator.cachedClosedCandlesBySymbol["BTC/USDT"] = [closedBar]

        // No live quote present -> MUST NOT fall back to cached closed candle close
        let mapWithoutLive = coordinator.currentLivePricesMap(nowEpochSeconds: now)
        XCTAssertNil(mapWithoutLive["BTC/USDT"], "currentLivePricesMap() must NEVER fall back to cachedClosedCandlesBySymbol")

        // Stale/offline live quote (> 60s old) -> MUST be excluded
        coordinator.livePriceService.ingestExternalQuote(LivePriceQuote(
            symbol: "BTC/USDT",
            price: 64_300,
            asOfEpochSeconds: now - 120,
            sourceLabel: "Binance Live",
            isStreaming: true
        ))
        let mapWithOffline = coordinator.currentLivePricesMap(nowEpochSeconds: now)
        XCTAssertNil(mapWithOffline["BTC/USDT"], "Offline quotes (> 60s old) must not enter currentLivePricesMap()")

        // Fresh live quote -> MUST be returned
        coordinator.livePriceService.ingestExternalQuote(LivePriceQuote(
            symbol: "BTC/USDT",
            price: 65_123.45,
            asOfEpochSeconds: now - 3,
            sourceLabel: "Binance Live",
            isStreaming: true
        ))
        let mapWithFresh = coordinator.currentLivePricesMap(nowEpochSeconds: now)
        XCTAssertEqual(mapWithFresh["BTC/USDT"], 65_123.45)
    }

    @MainActor
    func testP001SignalJournalCoordinatorLiveTicksAreDisplayOnlyAndNeverCloseTrade() async throws {
        let store = ConfluenceDataStore(inMemory: true)
        let suiteName = "confluence.test.p001.journal.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base: TimeInterval = 1_760_000_000
        let liveTrade = TrackedJournalTrade(
            id: "tj-live-display-only",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .live,
            score: 84.0,
            signalBarTimestamp: base,
            entryZoneLow: 59_900,
            entryZoneHigh: 60_100,
            entryPrice: 60_000,
            fillPrice: 60_000,
            stopLoss: 59_000,
            target1: 62_000,
            target2: 64_000,
            isTP2Enabled: true,
            currentPrice: 60_000,
            createdAt: base + 3_600,
            filledAt: base + 3_600
        )
        _ = store.upsertTrackedJournalEntry(liveTrade)

        let coordinator = SignalJournalCoordinator(store: store, defaults: defaults)
        XCTAssertEqual(coordinator.allEntries.first?.status, .live)

        // Enqueue an unclosed live tick spiking past TP1 (62,500 > 62,000) and flush immediately
        coordinator.enqueueLiveQuote(LivePriceQuote(
            symbol: "BTC/USDT",
            price: 62_500,
            asOfEpochSeconds: base + 4_200,
            sourceLabel: "Binance Live",
            isStreaming: true
        ))
        await coordinator.flushPendingLiveTicks()

        // Display-only slot updates immediately
        let slotMetrics = try XCTUnwrap(coordinator.liveTickSlot(for: liveTrade.id).metrics)
        XCTAssertEqual(slotMetrics.price, 62_500, accuracy: 1e-6)
        XCTAssertEqual(slotMetrics.rMultiple, 2.5, accuracy: 1e-4)

        // Authoritative trade status in memory and SwiftData stays strictly `.live` (unclosed tick NEVER promotes/closes)
        let inMemory = try XCTUnwrap(coordinator.allEntries.first { $0.id == liveTrade.id })
        XCTAssertEqual(inMemory.status, .live)
        XCTAssertFalse(inMemory.isWinLocked)
        XCTAssertNil(inMemory.closedAt)
        XCTAssertEqual(store.loadTrackedJournalEntries().first { $0.id == liveTrade.id }?.status, .live)
    }

    func testP010ResolveServerClockPrefersPerResponseServerDateOverFallbackSkew() {
        let localCaptured: TimeInterval = 1_760_000_100
        let localNow: TimeInterval = 1_760_000_102 // 2s later after positioning/orderflow calls
        let responseServerDate: TimeInterval = 1_760_000_098 // true server clock is -2s relative to local

        let resolved = MarketScannerCoordinator.resolveServerClock(
            responseServerDateEpochSeconds: responseServerDate,
            responseCapturedAtLocalEpochSeconds: localCaptured,
            nowLocalEpochSeconds: localNow,
            fallbackClockSkewSeconds: -600.0 // poisoned global fallback must be ignored
        )
        XCTAssertEqual(resolved.clockSkew, -2.0, accuracy: 1e-6)
        XCTAssertEqual(resolved.serverNow, 1_760_000_100, accuracy: 1e-6)

        // Nil responseServerDate cleanly falls back to HTTP client skew
        let fallback = MarketScannerCoordinator.resolveServerClock(
            responseServerDateEpochSeconds: nil,
            responseCapturedAtLocalEpochSeconds: localCaptured,
            nowLocalEpochSeconds: localNow,
            fallbackClockSkewSeconds: 4.5
        )
        XCTAssertEqual(fallback.clockSkew, 4.5, accuracy: 1e-6)
        XCTAssertEqual(fallback.serverNow, localNow + 4.5, accuracy: 1e-6)
    }
}
