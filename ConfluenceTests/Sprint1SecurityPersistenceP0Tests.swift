import Foundation
import CryptoKit
import Security
import UIKit
import WebKit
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
        let (settings, defaults, suiteName) = makeIsolatedSettingsStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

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

        let loadResult = await vault.load()
        guard case .loaded(let loaded) = loadResult else {
            XCTFail("Expected .loaded cookie records, got \(loadResult)")
            return
        }
        XCTAssertEqual(loaded.count, 2, "Only strict TradingView cookies must load back")
        XCTAssertEqual(Set(loaded.map(\.domain)), Set([".tradingview.com", "www.tradingview.com"]))
        XCTAssertNil(evilCookie.toHTTPCookie(nowEpochSeconds: Date().timeIntervalSince1970))
        XCTAssertNil(spoofCookie.toHTTPCookie(nowEpochSeconds: Date().timeIntervalSince1970))

        // Wrong symmetric key must report .transientFailure (never .empty) so vault is not wiped
        let wrongKeyVault = CookieVaultStorage(directoryURL: tempDir, keyDataProvider: { wrongKeyData })
        let wrongLoaded = await wrongKeyVault.load()
        XCTAssertEqual(wrongLoaded, .transientFailure)

        // 3. Logout clear removes sealed vault permanently
        await vault.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedURL.path))
        let afterClear = await vault.load()
        XCTAssertEqual(afterClear, .empty)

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

        let migratedResult = await migrationVault.load()
        guard case .loaded(let migrated) = migratedResult else {
            XCTFail("Expected .loaded migrated cookies, got \(migratedResult)")
            return
        }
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
        let (sourceSettings, sourceDefaults, sourceSuite) = makeIsolatedSettingsStore()
        let prevQuarantineFlag = UserDefaults.standard.object(forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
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
        let (localSettings, localDefaults, localSuite) = makeIsolatedSettingsStore()
        defer { localDefaults.removePersistentDomain(forName: localSuite) }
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
        let (settings, defaults, suiteName) = makeIsolatedSettingsStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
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

    func testP010ResolveServerClockPrefersVerifiedClockSkewOverFallbackAndEliminatesHTFStallDrift() {
        let localNow: TimeInterval = 1_760_000_112 // e.g., 12s after HTF retry stall

        // Pre-verified skew computed at exact HTTP receiveDate (-2.0s) is immune to subsequent HTF stall drift
        let resolved = MarketScannerCoordinator.resolveServerClock(
            verifiedClockSkewSeconds: -2.0,
            nowLocalEpochSeconds: localNow,
            fallbackClockSkewSeconds: -600.0
        )
        XCTAssertEqual(resolved.clockSkew, -2.0, accuracy: 1e-6)
        XCTAssertEqual(resolved.serverNow, localNow - 2.0, accuracy: 1e-6)

        // Nil verifiedClockSkewSeconds (e.g., CDN Age: 600 or missing Date header) falls back cleanly to HTTPClient skew
        let fallback = MarketScannerCoordinator.resolveServerClock(
            verifiedClockSkewSeconds: nil,
            nowLocalEpochSeconds: localNow,
            fallbackClockSkewSeconds: 240.0
        )
        XCTAssertEqual(fallback.clockSkew, 240.0, accuracy: 1e-6)
        XCTAssertEqual(fallback.serverNow, localNow + 240.0, accuracy: 1e-6)
    }

    // MARK: - Iteration 2 Challenger Regression Tests (P0-13, P0-12, P0-01, P0-03)

    @MainActor
    func testP013V3ArchiveRejectsAllSHA256IntegrityBypasses() throws {
        let store = ConfluenceDataStore(inMemory: true)
        let (settings, defaults, suiteName) = makeIsolatedSettingsStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let archive = BackupArchiveService.buildArchive(
            settings: settings.payload,
            store: store,
            appVersion: "3.0.0"
        )
        let encoded = try BackupArchiveService.encodeRedactedArchiveData(archive)
        let rawBaseObj = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let baseObj = try XCTUnwrap(rawBaseObj)

        // 1. Deleted integritySHA256 key on v3 archive -> MUST throw .integrityCheckFailed
        var deletedKeyObj = baseObj
        deletedKeyObj.removeValue(forKey: "integritySHA256")
        let deletedKeyData = try JSONSerialization.data(withJSONObject: deletedKeyObj)
        XCTAssertThrowsError(try BackupArchiveService.decodeAndValidateArchive(from: deletedKeyData)) { error in
            guard case BackupArchiveError.integrityCheckFailed = error else {
                XCTFail("Expected integrityCheckFailed when integritySHA256 is deleted on v3, got \(error)")
                return
            }
        }

        // 2. Null integritySHA256 on v3 archive -> MUST throw .integrityCheckFailed
        var nullKeyObj = baseObj
        nullKeyObj["integritySHA256"] = NSNull()
        let nullKeyData = try JSONSerialization.data(withJSONObject: nullKeyObj)
        XCTAssertThrowsError(try BackupArchiveService.decodeAndValidateArchive(from: nullKeyData)) { error in
            guard case BackupArchiveError.integrityCheckFailed = error else {
                XCTFail("Expected integrityCheckFailed when integritySHA256 is null, got \(error)")
                return
            }
        }

        // 3. Non-string integritySHA256 (e.g. 12345) -> MUST throw .integrityCheckFailed AND fail strict Codable decode
        var numberKeyObj = baseObj
        numberKeyObj["integritySHA256"] = 12345
        let numberKeyData = try JSONSerialization.data(withJSONObject: numberKeyObj)
        XCTAssertThrowsError(try BackupArchiveService.decodeAndValidateArchive(from: numberKeyData)) { error in
            guard case BackupArchiveError.integrityCheckFailed = error else {
                XCTFail("Expected integrityCheckFailed when integritySHA256 is non-string, got \(error)")
                return
            }
        }
        XCTAssertThrowsError(
            try JSONDecoder().decode(ConfluenceBackupArchive.self, from: numberKeyData),
            "ConfluenceBackupArchive.init(from:) must decode integritySHA256 strictly (no try?)"
        )

        // 4. Empty/whitespace integritySHA256 -> MUST throw .integrityCheckFailed
        var emptyKeyObj = baseObj
        emptyKeyObj["integritySHA256"] = "   "
        let emptyKeyData = try JSONSerialization.data(withJSONObject: emptyKeyObj)
        XCTAssertThrowsError(try BackupArchiveService.decodeAndValidateArchive(from: emptyKeyData)) { error in
            guard case BackupArchiveError.integrityCheckFailed = error else {
                XCTFail("Expected integrityCheckFailed when integritySHA256 is blank, got \(error)")
                return
            }
        }
    }

    @MainActor
    func testP013MergeBlocksIntraArchiveCrossTableEqualRankAndJournalEntryDowngrades() throws {
        let base: TimeInterval = 1_760_000_000
        let (settings, defaults, suiteName) = makeIsolatedSettingsStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        func makeOutcome(id: String, status: SignalOutcomeStatus, r: Double) -> SignalOutcomeRecord {
            SignalOutcomeRecord(
                signalId: id,
                symbol: "BTC/USDT",
                marketClass: .crypto,
                category: .strongSignal,
                direction: .long,
                predictedProbability: 0.84,
                status: status,
                netReturnPercent: r * 2.0,
                rMultiple: r,
                strategyIds: [StrategyID.ictBos.rawValue],
                hadMacroCatalyst: false,
                resolvedAtEpochSeconds: base + 7_200,
                timeframe: .h1,
                lifecycleStatus: .resolved,
                filledAtEpochSeconds: base + 3_600,
                fillWindowBars: 12,
                isLegacyImmediateFill: false
            )
        }

        func makeLedger(id: String, status: TradeLedgerStatus, r: Double) -> TradeLedgerSnapshot {
            TradeLedgerSnapshot(
                fingerprint: id,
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
                status: status,
                netRMultiple: r,
                createdAt: Date(timeIntervalSince1970: base),
                exitedAt: Date(timeIntervalSince1970: base + 7_200)
            )
        }

        // Local store setup:
        // - fp-local-sl: local TradeLedgerEntry = .slLoss (rank 2, NO PersistedOutcomeRecord)
        // - fp-local-tp2: local PersistedOutcomeRecord = .hitTP2 (3.2R) + ledger .tp2Win (3.2R)
        // - j-closed: local closed JournalEntry (.win, "Local closed note")
        // - j-open-edited: local open JournalEntry (.open, "Local manual note")
        // - j-open-advance: local open JournalEntry (.open) -> archive resolves to .win (allowed!)
        let localStore = ConfluenceDataStore(inMemory: true)
        localStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-local-sl", status: .slLoss, r: -1.0))
        localStore.updateOutcome(makeOutcome(id: "fp-local-tp2", status: .hitTP2, r: 3.2))
        localStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-local-tp2", status: .tp2Win, r: 3.2))
        localStore.upsertJournalEntry(JournalEntrySnapshot(
            id: "j-closed", symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1,
            direction: .long, plannedEntry: 100, stopLoss: 98, tp1: 104,
            outcome: .win, actualRMultiple: 2.0, notes: "Local closed note"
        ))
        localStore.upsertJournalEntry(JournalEntrySnapshot(
            id: "j-open-edited", symbol: "ETH/USDT", marketClass: .crypto, timeframe: .h1,
            direction: .long, plannedEntry: 3000, stopLoss: 2950, tp1: 3100,
            outcome: .open, notes: "Local manual note"
        ))
        localStore.upsertJournalEntry(JournalEntrySnapshot(
            id: "j-open-advance", symbol: "SOL/USDT", marketClass: .crypto, timeframe: .h1,
            direction: .long, plannedEntry: 150, stopLoss: 145, tp1: 160,
            outcome: .open, notes: "Initial open note"
        ))

        // Craft archive testing ALL 4 merge attack cases + 1 valid clean pair:
        // 1. Intra-archive duplicate outcomes: [fp-intra: .hitTP2 (3.0R), fp-intra: .hitTP1 (1.5R)]
        // 2. Cross-table new signal: tradeLedger[fp-cross: .tp2Win] + outcomes[fp-cross: .hitTP1]
        // 3. Cross-table rank-2 overwrite: archive outcome[fp-local-sl: .expired] vs local ledger .slLoss
        // 4. Equal-rank terminal overwrite: archive outcome[fp-local-tp2: .hitTP2 (1.8R)] vs local .hitTP2 (3.2R)
        // 5. JournalEntry overwrites: stale .open over j-closed, stale .open over j-open-edited, valid .win over j-open-advance
        // 6. Clean normal new pair: tradeLedger[fp-clean-pair: .tp2Win] + outcomes[fp-clean-pair: .hitTP2]
        let archive = ConfluenceBackupArchive(
            schemaVersion: ConfluenceBackupArchive.currentSchemaVersion,
            appVersion: "3.0.0",
            settings: settings.payload,
            signals: [],
            outcomes: [
                makeOutcome(id: "fp-intra", status: .hitTP2, r: 3.0),
                makeOutcome(id: "fp-intra", status: .hitTP1, r: 1.5),
                makeOutcome(id: "fp-cross", status: .hitTP1, r: 1.5),
                makeOutcome(id: "fp-local-sl", status: .expired, r: 0.0),
                makeOutcome(id: "fp-local-tp2", status: .hitTP2, r: 1.8),
                makeOutcome(id: "fp-clean-pair", status: .hitTP2, r: 2.8)
            ],
            tradeLedger: [
                makeLedger(id: "fp-cross", status: .tp2Win, r: 3.0),
                makeLedger(id: "fp-clean-pair", status: .tp2Win, r: 2.8)
            ],
            journalEntries: [
                JournalEntrySnapshot(
                    id: "j-closed", symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1,
                    direction: .long, plannedEntry: 100, stopLoss: 98, tp1: 104,
                    outcome: .open, notes: "Stale backup open"
                ),
                JournalEntrySnapshot(
                    id: "j-open-edited", symbol: "ETH/USDT", marketClass: .crypto, timeframe: .h1,
                    direction: .long, plannedEntry: 3000, stopLoss: 2950, tp1: 3100,
                    outcome: .open, notes: "Stale backup note"
                ),
                JournalEntrySnapshot(
                    id: "j-open-advance", symbol: "SOL/USDT", marketClass: .crypto, timeframe: .h1,
                    direction: .long, plannedEntry: 150, stopLoss: 145, tp1: 160,
                    outcome: .win, actualRMultiple: 2.0, notes: "Resolved from backup"
                )
            ]
        )
        let encoded = try BackupArchiveService.encodeRedactedArchiveData(archive)

        _ = try BackupArchiveService.restoreArchive(
            from: encoded,
            mode: .merge,
            settingsStore: settings,
            dataStore: localStore
        )

        let outcomesById = Dictionary(localStore.fetchOutcomeRecords().map { ($0.signalId, $0) }, uniquingKeysWith: { _, latest in latest })
        let ledgerById = Dictionary(localStore.fetchTradeLedger(limit: 0).map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
        let journalById = Dictionary(localStore.fetchJournalEntries(limit: 0).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 1. Intra-archive [hitTP2, hitTP1] must NOT downgrade to hitTP1
        XCTAssertEqual(outcomesById["fp-intra"]?.status, .hitTP2)
        XCTAssertEqual(outcomesById["fp-intra"]?.rMultiple ?? 0, 3.0, accuracy: 1e-6)

        // 2. Cross-table [tradeLedger: .tp2Win, outcome: .hitTP1] must NOT downgrade ledger to .tp1Win
        XCTAssertEqual(ledgerById["fp-cross"]?.status, .tp2Win)
        XCTAssertNil(outcomesById["fp-cross"], "Downgraded .hitTP1 outcome must be skipped when archive ledger already recorded .tp2Win")

        // 3. Local .slLoss (rank 2) must NOT be overwritten by backup .expired (rank 2)
        XCTAssertEqual(ledgerById["fp-local-sl"]?.status, .slLoss)
        XCTAssertNil(outcomesById["fp-local-sl"])

        // 4. Local .hitTP2 (3.2R) must NOT be overwritten by backup .hitTP2 (1.8R)
        XCTAssertEqual(outcomesById["fp-local-tp2"]?.status, .hitTP2)
        XCTAssertEqual(outcomesById["fp-local-tp2"]?.rMultiple ?? 0, 3.2, accuracy: 1e-6)

        // 5. Local JournalEntry rows preserved unless advancing .open -> resolved
        XCTAssertEqual(journalById["j-closed"]?.outcome, .win)
        XCTAssertEqual(journalById["j-closed"]?.notes, "Local closed note")
        XCTAssertEqual(journalById["j-open-edited"]?.notes, "Local manual note")
        XCTAssertEqual(journalById["j-open-advance"]?.outcome, .win)

        // 6. Clean matching archive pair restores BOTH tradeLedger and outcome cleanly
        XCTAssertEqual(ledgerById["fp-clean-pair"]?.status, .tp2Win)
        XCTAssertEqual(outcomesById["fp-clean-pair"]?.status, .hitTP2)
    }

    func testP012AndP013RejectMalformedRFC1035TradingViewDomainsAndChartURLs() {
        let malformedDomains = [
            "evil..tradingview.com",
            ".evil..tradingview.com",
            "evil.com/.tradingview.com",
            "evil.com@.tradingview.com",
            "evil.com?.tradingview.com",
            "evil.com#.tradingview.com",
            "foo bar.tradingview.com",
            "evil\r\n.tradingview.com",
            "evil:80.tradingview.com",
            "-bad.tradingview.com",
            "bad-.tradingview.com",
            "tradingview.com.",
            " tradingview.com "
        ]
        for raw in malformedDomains {
            XCTAssertFalse(
                TradingViewWebSessionManager.isStrictTradingViewHost(raw),
                "Malformed TV host '\(raw)' must be rejected"
            )
            XCTAssertFalse(
                TradingViewWebSessionManager.isStrictTradingViewCookieDomain(raw),
                "Malformed TV cookie domain '\(raw)' must be rejected"
            )
        }

        XCTAssertTrue(BackupArchiveService.isStrictTradingViewChartURL("https://www.tradingview.com/chart/AbCd123/?symbol=BINANCE:BTCUSDT"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://.tradingview.com/chart/abc"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://evil..tradingview.com/chart/abc"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://user:pass@www.tradingview.com/chart/abc"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://user@www.tradingview.com/chart/abc"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("http://www.tradingview.com/chart/abc"))
    }

    @MainActor
    func testP012TransientKeychainErrorReseedTimeoutAndFailedMigrationNeverWipeCookies() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence_p012_races_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let futureExp = Date().timeIntervalSince1970 + 86_400
        let sessionCookie = PersistedWebCookieRecord(
            name: "sessionid",
            value: "tv_live_cookie_abc",
            domain: ".tradingview.com",
            path: "/",
            expiresEpochSeconds: futureExp,
            isSecure: true,
            isHTTPOnly: true
        )

        // Seed a valid sealed cookie vault on disk
        let seedVault = CookieVaultStorage(directoryURL: tempDir, keyDataProvider: { keyData })
        let savedSeed = await seedVault.save([sessionCookie])
        XCTAssertTrue(savedSeed)
        let rawSealedURL = await seedVault.sealedVaultURL()
        let sealedURL = try XCTUnwrap(rawSealedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))

        // 1. Transient Keychain error (-25308 errSecInteractionNotAllowed) on initial load:
        //    hasCompletedInitialCookieReseed MUST stay false and persistCookieRecords([]) MUST NOT wipe sealed vault!
        let lockedVault = CookieVaultStorage(directoryURL: tempDir, keyDataProvider: {
            throw KeychainError.osStatus(errSecInteractionNotAllowed)
        })
        let lockedLoadResult = await lockedVault.load()
        XCTAssertEqual(lockedLoadResult, .transientFailure)

        let lockedManager = TradingViewWebSessionManager(cookieVault: lockedVault)
        let lockedOutcome = await lockedManager.runInitialCookieReseed(timeoutMilliseconds: 500)
        XCTAssertEqual(lockedOutcome, .transientFailure)
        XCTAssertFalse(lockedManager.hasCompletedInitialCookieReseed)
        await lockedManager.persistCookieRecords([])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: sealedURL.path),
            "Transient Keychain error must NEVER cause persistCookiesNow to delete tv_session_cookies.sealed"
        )

        // 2. Reseed timeout fires while Keychain/disk load is still pending:
        //    hasCompletedInitialCookieReseed MUST stay false and persistCookieRecords([]) MUST NOT wipe sealed vault!
        let slowVault = CookieVaultStorage(directoryURL: tempDir, keyDataProvider: {
            try await Task.sleep(for: .milliseconds(400))
            return keyData
        })
        let slowManager = TradingViewWebSessionManager(cookieVault: slowVault)
        let timeoutOutcome = await slowManager.runInitialCookieReseed(timeoutMilliseconds: 40)
        XCTAssertEqual(timeoutOutcome, .timedOut)
        XCTAssertFalse(slowManager.hasCompletedInitialCookieReseed)
        try? await Task.sleep(for: .milliseconds(30))
        await slowManager.persistCookieRecords([])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: sealedURL.path),
            "Reseed timeout must NEVER cause persistCookiesNow to delete tv_session_cookies.sealed"
        )

        // 3. Clean sign-out after a clean reseed DOES wipe the sealed vault
        let signOutDir = tempDir.appendingPathComponent("signout", isDirectory: true)
        try FileManager.default.createDirectory(at: signOutDir, withIntermediateDirectories: true)
        let signOutVault = CookieVaultStorage(directoryURL: signOutDir, keyDataProvider: { keyData })
        let signOutManager = TradingViewWebSessionManager(cookieVault: signOutVault)
        let cleanOutcome = await signOutManager.runInitialCookieReseed(timeoutMilliseconds: 500)
        XCTAssertEqual(cleanOutcome, .completedCleanly)
        XCTAssertTrue(signOutManager.hasCompletedInitialCookieReseed)
        await signOutManager.persistCookieRecords([sessionCookie])
        let rawSignOutSealedURL = await signOutVault.sealedVaultURL()
        let signOutSealedURL = try XCTUnwrap(rawSignOutSealedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: signOutSealedURL.path))
        await signOutManager.persistCookieRecords([])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: signOutSealedURL.path),
            "Normal sign-out after clean reseed must wipe tv_session_cookies.sealed"
        )

        // 4. Legacy plaintext migration with transient Keychain error MUST preserve tv_session_cookies.json for retry
        let migFailDir = tempDir.appendingPathComponent("migration_fail", isDirectory: true)
        try FileManager.default.createDirectory(at: migFailDir, withIntermediateDirectories: true)
        let failingMigVault = CookieVaultStorage(directoryURL: migFailDir, keyDataProvider: {
            throw KeychainError.osStatus(errSecInteractionNotAllowed)
        })
        let rawLegacyURL = await failingMigVault.legacyPlaintextURL()
        let legacyURL = try XCTUnwrap(rawLegacyURL)
        try JSONEncoder().encode([sessionCookie]).write(to: legacyURL, options: .atomic)

        let failedMigResult = await failingMigVault.load()
        XCTAssertEqual(failedMigResult, .transientFailure)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: legacyURL.path),
            "Failed legacy migration must preserve tv_session_cookies.json until sealed write succeeds"
        )

        // Subsequent launch with unlocked Keychain completes migration cleanly and deletes legacy plaintext
        let retryMigVault = CookieVaultStorage(directoryURL: migFailDir, keyDataProvider: { keyData })
        let retryMigResult = await retryMigVault.load()
        guard case .loaded(let migratedRecords) = retryMigResult else {
            XCTFail("Expected .loaded after Keychain unlock retry, got \(retryMigResult)")
            return
        }
        XCTAssertEqual(migratedRecords.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
    }

    @MainActor
    func testP001CaptureFromScanUsesClosedCandleOnlyAndReservesLivePricesForDisplaySlot() throws {
        let store = ConfluenceDataStore(inMemory: true)
        let suiteName = "confluence.test.p001.capture.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = SignalJournalCoordinator(store: store, defaults: defaults)
        let base: TimeInterval = 1_760_000_000

        // Case 1: Closed bar closed at 101.0 (ABOVE entry zone [99.8, 100.2]), while unclosed live quote
        // sits right inside entry zone at 100.0 -> authoritative entry MUST start `.pending`, NOT `.live`!
        let closedBarAboveZone = Candle(
            openTimeEpochSeconds: base,
            closeTimeEpochSeconds: base + 3_600,
            open: 100.5,
            high: 101.3,
            low: 100.4,
            close: 101.0,
            volume: 1_200,
            isClosed: true
        )
        let pendingSig = makeSignal(
            fingerprint: "fp-capture-pending",
            symbol: "BTC/USDT",
            timeframe: .h1,
            barClose: base + 3_600
        )
        let capturedPending = coordinator.captureFromScan(
            signals: [pendingSig],
            traps: [],
            candlesBySymbol: ["BTC/USDT": [closedBarAboveZone]],
            livePrices: ["BTC/USDT": 100.0],
            timeframe: .h1,
            now: base + 3_650
        )
        XCTAssertEqual(capturedPending, 1)
        let createdPending = try XCTUnwrap(coordinator.allEntries.first { $0.symbol == "BTC/USDT" })
        XCTAssertEqual(createdPending.status, .pending, "Unclosed live quote inside entry zone must NEVER trigger authoritative immediate_zone_fill")
        XCTAssertNil(createdPending.fillPrice)
        XCTAssertNil(createdPending.filledAt)
        XCTAssertEqual(coordinator.liveTickSlot(for: createdPending.id).metrics?.price ?? 0, 100.0, accuracy: 1e-6)

        // Case 2: Closed bar closed at 100.0 (inside entry zone [99.8, 100.2]), while unclosed live quote
        // wicked past 0.10R adverse to 99.0 -> valid closed-bar setup MUST still be captured (never dropped!)
        // with fillPrice == 100.0 (closed bar close), while display slot shows live mark 99.0.
        let closedBarInZone = Candle(
            openTimeEpochSeconds: base,
            closeTimeEpochSeconds: base + 3_600,
            open: 100.2,
            high: 100.4,
            low: 99.9,
            close: 100.0,
            volume: 1_500,
            isClosed: true
        )
        let ethSig = makeSignal(
            fingerprint: "fp-capture-closed-fill",
            symbol: "ETH/USDT",
            timeframe: .h1,
            barClose: base + 3_600
        )
        let capturedClosedFill = coordinator.captureFromScan(
            signals: [ethSig],
            traps: [],
            candlesBySymbol: ["ETH/USDT": [closedBarInZone]],
            livePrices: ["ETH/USDT": 99.0],
            timeframe: .h1,
            now: base + 3_650
        )
        XCTAssertEqual(capturedClosedFill, 1, "Unclosed live wick past 0.10R must NEVER drop a valid closed-bar setup")
        let createdEth = try XCTUnwrap(coordinator.allEntries.first { $0.symbol == "ETH/USDT" })
        XCTAssertEqual(createdEth.status, .live)
        XCTAssertEqual(createdEth.fillPrice ?? 0, 100.0, accuracy: 1e-6)
        XCTAssertEqual(coordinator.liveTickSlot(for: createdEth.id).metrics?.price ?? 0, 99.0, accuracy: 1e-6)
    }

    @MainActor
    func testP003LegacyTrapKeyBackfillPrefersLatestActionableMatchingTrap() throws {
        let store = ConfluenceDataStore(inMemory: true)
        let (settings, defaults, suiteName) = makeIsolatedSettingsStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let base: TimeInterval = 1_760_000_000

        let olderInvalidTrap = BehavioralTrap(
            id: "trap-old-invalid",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 63_000,
            extremePrice: 63_400,
            triggerBarIndex: 1,
            triggerEpochSeconds: base - 14_400,
            state: .invalid,
            expiresAtEpochSeconds: base,
            pierceATRMultiple: 0.6,
            detail: "Old invalidated bull trap",
            computedScore: 68,
            alignedPillarCount: 2
        )
        let latestActionableTrap = BehavioralTrap(
            id: "trap-latest-actionable",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 64_000,
            extremePrice: 64_500,
            triggerBarIndex: 5,
            triggerEpochSeconds: base,
            state: .trigger,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.8,
            detail: "Fresh actionable bull trap",
            computedScore: 82,
            alignedPillarCount: 3
        )

        let trapSignal = TradeSignal(
            id: "fp-legacy-trap-backfill",
            fingerprint: "fp-legacy-trap-backfill",
            symbol: "BTC/USDT",
            displayName: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            tier: .trapWarning,
            confidencePercent: 82.0,
            regime: .meanReverting,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .short,
            generatedAtEpochSeconds: base,
            barCloseEpochSeconds: base,
            levels: makeLevels(entryLow: 63_900, entryHigh: 64_100, entryMid: 64_000, stopLoss: 64_600, tp1: 62_800, tp2: 62_200),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: makePsychologyReport(),
            overlays: ChartOverlayData(traps: [olderInvalidTrap, latestActionableTrap]),
            dataProvider: "Binance Vision"
        )
        store.upsertSignal(trapSignal)

        // Legacy outcome record lacking trapKey (`trapKey: nil`)
        let legacyOutcome = SignalOutcomeRecord(
            signalId: trapSignal.fingerprint,
            symbol: "BTC/USDT",
            marketClass: .crypto,
            category: .trapAlert,
            direction: .short,
            predictedProbability: 0.82,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 2.0,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 7_200,
            timeframe: .h1,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: base + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false,
            trapKey: nil
        )
        store.updateOutcome(legacyOutcome)

        // Matching TrapLogEntry for the latest actionable trap
        let matchingTrapLog = TrapLogSnapshot(
            trapKey: "BTC/USDT|1h|BULL TRAP|\(Int(base))",
            symbol: "BTC/USDT",
            timeframe: .h1,
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            priceLevel: 64_000,
            positioningContext: "OKX",
            triggeredAt: Date(timeIntervalSince1970: base),
            activatedAt: Date(timeIntervalSince1970: base + 3_600),
            returnedAt: Date(timeIntervalSince1970: base + 7_200),
            invalidatedAt: nil,
            currentState: .returned,
            postTrapOutcome: .respected,
            isBackfilled: false
        )
        store.upsertTrapLogSnapshot(matchingTrapLog)

        let coordinator = MarketScannerCoordinator(settings: settings, store: store)
        let trapCard = try XCTUnwrap(coordinator.originWinRates.first { $0.group == .trapAlerts })
        XCTAssertEqual(
            trapCard.wins,
            1,
            "Legacy trapKey backfill must select the latest actionable same-direction trap so TrapLogEntry deduplicates cleanly instead of double-counting"
        )
    }

    // MARK: - Iteration 3 Challenger Regression Tests (P0-13 Cross-Table Merge Upgrade)

    @MainActor
    func testP013MergeUpgradesLocalTP1ToTP2AndExpiredToTP1WithoutCrossTableSplitBrain() throws {
        let base: TimeInterval = 1_760_000_000
        let (sourceSettings, sourceDefaults, sourceSuite) = makeIsolatedSettingsStore()
        let prevQuarantineFlag = UserDefaults.standard.object(forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            if let prev = prevQuarantineFlag {
                UserDefaults.standard.set(prev, forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ConfluenceDataStore.quarantineMigrationDefaultsKey)
            }
        }

        func makeOutcome(id: String, status: SignalOutcomeStatus, r: Double) -> SignalOutcomeRecord {
            SignalOutcomeRecord(
                signalId: id,
                symbol: "BTC/USDT",
                marketClass: .crypto,
                category: .strongSignal,
                direction: .long,
                predictedProbability: 0.84,
                status: status,
                netReturnPercent: r * 2.0,
                rMultiple: r,
                strategyIds: [StrategyID.ictBos.rawValue],
                hadMacroCatalyst: false,
                resolvedAtEpochSeconds: base + 10_800,
                timeframe: .h1,
                lifecycleStatus: .resolved,
                filledAtEpochSeconds: status == .expired ? nil : base + 3_600,
                fillWindowBars: 12,
                isLegacyImmediateFill: false
            )
        }

        func makeLedger(id: String, status: TradeLedgerStatus, r: Double) -> TradeLedgerSnapshot {
            TradeLedgerSnapshot(
                fingerprint: id,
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
                status: status,
                netRMultiple: r,
                createdAt: Date(timeIntervalSince1970: base),
                exitedAt: Date(timeIntervalSince1970: base + 10_800)
            )
        }

        // Seed local store with older states:
        // 1. fp-upgrade-tp1-to-tp2: local TP1 (rank 3, 1.5R) in both tables
        // 2. fp-upgrade-exp-to-tp1: local expired (rank 2, 0.0R) in both tables
        // 3. fp-local-tp2-no-outcome: local TP2 (rank 4, 3.2R) in TradeLedger ONLY (no local outcome row)
        let localStore = ConfluenceDataStore(inMemory: true)
        localStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-upgrade-tp1-to-tp2", status: .tp1Win, r: 1.5))
        localStore.updateOutcome(makeOutcome(id: "fp-upgrade-tp1-to-tp2", status: .hitTP1, r: 1.5))
        localStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-upgrade-exp-to-tp1", status: .expired, r: 0.0))
        localStore.updateOutcome(makeOutcome(id: "fp-upgrade-exp-to-tp1", status: .expired, r: 0.0))
        localStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-local-tp2-no-outcome", status: .tp2Win, r: 3.2))

        // Build a genuine v3 archive via buildArchive(...) containing upgraded TP2 / TP1 states
        // plus an equal-rank lower-R TP2 entry for fp-local-tp2-no-outcome that must remain blocked.
        let sourceStore = ConfluenceDataStore(inMemory: true)
        sourceStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-upgrade-tp1-to-tp2", status: .tp2Win, r: 3.0))
        sourceStore.updateOutcome(makeOutcome(id: "fp-upgrade-tp1-to-tp2", status: .hitTP2, r: 3.0))
        sourceStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-upgrade-exp-to-tp1", status: .tp1Win, r: 1.5))
        sourceStore.updateOutcome(makeOutcome(id: "fp-upgrade-exp-to-tp1", status: .hitTP1, r: 1.5))
        sourceStore.upsertTradeLedgerSnapshot(makeLedger(id: "fp-local-tp2-no-outcome", status: .tp2Win, r: 1.8))
        sourceStore.updateOutcome(makeOutcome(id: "fp-local-tp2-no-outcome", status: .hitTP2, r: 1.8))

        let archive = BackupArchiveService.buildArchive(
            settings: sourceSettings.payload,
            store: sourceStore,
            appVersion: "3.0.0"
        )
        let encoded = try BackupArchiveService.encodeRedactedArchiveData(archive)

        let (localSettings, localDefaults, localSuite) = makeIsolatedSettingsStore()
        defer { localDefaults.removePersistentDomain(forName: localSuite) }
        let summary = try BackupArchiveService.restoreArchive(
            from: encoded,
            mode: .merge,
            settingsStore: localSettings,
            dataStore: localStore
        )

        XCTAssertEqual(summary.outcomesImported, 2, "Only the 2 strictly-upgraded outcomes must be accepted in .merge")

        let ledgerById = Dictionary(localStore.fetchTradeLedger(limit: 0).map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
        let outcomesById = Dictionary(localStore.fetchOutcomeRecords().map { ($0.signalId, $0) }, uniquingKeysWith: { _, latest in latest })

        // 1. TP1 -> TP2 upgrade succeeds across BOTH TradeLedgerEntry and PersistedOutcomeRecord (zero split-brain)
        let upgradedTP2Ledger = try XCTUnwrap(ledgerById["fp-upgrade-tp1-to-tp2"])
        let upgradedTP2Outcome = try XCTUnwrap(outcomesById["fp-upgrade-tp1-to-tp2"])
        XCTAssertEqual(upgradedTP2Ledger.status, .tp2Win)
        XCTAssertEqual(upgradedTP2Ledger.netRMultiple, 3.0, accuracy: 1e-6)
        XCTAssertEqual(upgradedTP2Outcome.status, .hitTP2)
        XCTAssertEqual(upgradedTP2Outcome.rMultiple, 3.0, accuracy: 1e-6)

        // 2. Expired (rank 2) -> TP1 (rank 3) upgrade succeeds across BOTH tables (zero split-brain)
        let upgradedTP1Ledger = try XCTUnwrap(ledgerById["fp-upgrade-exp-to-tp1"])
        let upgradedTP1Outcome = try XCTUnwrap(outcomesById["fp-upgrade-exp-to-tp1"])
        XCTAssertEqual(upgradedTP1Ledger.status, .tp1Win)
        XCTAssertEqual(upgradedTP1Ledger.netRMultiple, 1.5, accuracy: 1e-6)
        XCTAssertEqual(upgradedTP1Outcome.status, .hitTP1)
        XCTAssertEqual(upgradedTP1Outcome.rMultiple, 1.5, accuracy: 1e-6)

        // 3. Pre-existing local TP2 (3.2R, no local outcome) MUST still block equal-rank archive .hitTP2 (1.8R)
        let guardedTP2Ledger = try XCTUnwrap(ledgerById["fp-local-tp2-no-outcome"])
        XCTAssertEqual(guardedTP2Ledger.status, .tp2Win)
        XCTAssertEqual(guardedTP2Ledger.netRMultiple, 3.2, accuracy: 1e-6)
        XCTAssertNil(outcomesById["fp-local-tp2-no-outcome"], "Equal-rank archive outcome must remain blocked when local ledger already holds rank 4 (.tp2Win)")
    }

    // MARK: - P0-12 Concurrency Regression: Sequence & Generation Guards Block Cookie Resurrection Races

    private actor DeterministicKeyGate {
        private var armed: Bool = false
        private var enteredContinuation: CheckedContinuation<Void, Never>?
        private var releaseContinuation: CheckedContinuation<Data, Never>?
        private var hasEntered: Bool = false
        private let keyData: Data

        init(keyData: Data) {
            self.keyData = keyData
        }

        func arm() {
            armed = true
            hasEntered = false
        }

        func provideKey() async -> Data {
            guard armed else { return keyData }
            armed = false
            hasEntered = true
            enteredContinuation?.resume()
            enteredContinuation = nil
            return await withCheckedContinuation { cont in
                releaseContinuation = cont
            }
        }

        func waitUntilSuspended() async {
            if hasEntered { return }
            await withCheckedContinuation { cont in
                enteredContinuation = cont
            }
        }

        func release() {
            releaseContinuation?.resume(returning: keyData)
            releaseContinuation = nil
        }
    }

    private actor SequentialInvocationCounter {
        private var count: Int = 0

        func next() -> Int {
            count += 1
            return count
        }
    }

    @MainActor
    func testP012CookieVaultClearSequenceAndGenerationGuardBlocksStaleAndMigrationResurrection() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence_p012_races_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let futureExp = Date().timeIntervalSince1970 + 86_400
        let sessionCookie = PersistedWebCookieRecord(
            name: "sessionid",
            value: "tv_race_guard_secret",
            domain: ".tradingview.com",
            path: "/",
            expiresEpochSeconds: futureExp,
            isSecure: true,
            isHTTPOnly: true
        )

        // 1. Stale generations (<= clearedUpToGeneration) are rejected even if queued AFTER clear(upToGeneration:)
        let genDir = tempDir.appendingPathComponent("gen_guard", isDirectory: true)
        try FileManager.default.createDirectory(at: genDir, withIntermediateDirectories: true)
        let genVault = CookieVaultStorage(directoryURL: genDir, keyDataProvider: { keyData })
        await genVault.clear(upToGeneration: 3)
        let savedGen2 = await genVault.save([sessionCookie], generation: 2)
        let savedGen3 = await genVault.save([sessionCookie], generation: 3)
        XCTAssertFalse(savedGen2, "Generation < clearedUpToGeneration must be rejected")
        XCTAssertFalse(savedGen3, "Generation == clearedUpToGeneration must be rejected")
        let rawGenSealedURL = await genVault.sealedVaultURL()
        let genSealedURL = try XCTUnwrap(rawGenSealedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: genSealedURL.path))
        let loadedAfterStale = await genVault.load()
        XCTAssertEqual(loadedAfterStale, .empty)

        let savedGen4 = await genVault.save([sessionCookie], generation: 4)
        XCTAssertTrue(savedGen4, "Fresh generation > clearedUpToGeneration must save cleanly")
        XCTAssertTrue(FileManager.default.fileExists(atPath: genSealedURL.path))

        // 2. In-flight save suspended at keyDataProvider() loses to concurrent same-generation clear()
        let inflightDir = tempDir.appendingPathComponent("inflight_save", isDirectory: true)
        try FileManager.default.createDirectory(at: inflightDir, withIntermediateDirectories: true)
        let saveGate = DeterministicKeyGate(keyData: keyData)
        await saveGate.arm()
        let inflightVault = CookieVaultStorage(directoryURL: inflightDir, keyDataProvider: {
            await saveGate.provideKey()
        })

        let inflightSaveTask = Task {
            await inflightVault.save([sessionCookie], generation: 7)
        }
        await saveGate.waitUntilSuspended()
        await inflightVault.clear(upToGeneration: 7)
        await saveGate.release()

        let inflightSaveResult = await inflightSaveTask.value
        XCTAssertFalse(inflightSaveResult, "In-flight save suspended during clear() must abort and never resurrect cookies")
        let rawInflightSealedURL = await inflightVault.sealedVaultURL()
        let inflightSealedURL = try XCTUnwrap(rawInflightSealedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inflightSealedURL.path))
        let inflightReload = await inflightVault.load()
        XCTAssertEqual(inflightReload, .empty)

        // 3. In-flight load() legacy plaintext migration suspended at keyDataProvider() loses to concurrent clear()
        let migDir = tempDir.appendingPathComponent("inflight_migration", isDirectory: true)
        try FileManager.default.createDirectory(at: migDir, withIntermediateDirectories: true)
        let migGate = DeterministicKeyGate(keyData: keyData)
        await migGate.arm()
        let migVault = CookieVaultStorage(directoryURL: migDir, keyDataProvider: {
            await migGate.provideKey()
        })
        let rawLegacyURL = await migVault.legacyPlaintextURL()
        let legacyURL = try XCTUnwrap(rawLegacyURL)
        let rawMigSealedURL = await migVault.sealedVaultURL()
        let migSealedURL = try XCTUnwrap(rawMigSealedURL)
        try JSONEncoder().encode([sessionCookie]).write(to: legacyURL, options: .atomic)

        let inflightMigTask = Task {
            await migVault.load()
        }
        await migGate.waitUntilSuspended()
        await migVault.clear(upToGeneration: 1)
        await migGate.release()

        let inflightMigResult = await inflightMigTask.value
        XCTAssertEqual(inflightMigResult, .empty, "Legacy migration interrupted by clear() must return .empty")
        XCTAssertFalse(FileManager.default.fileExists(atPath: migSealedURL.path), "Interrupted legacy migration must NOT recreate sealed vault")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path), "Legacy plaintext file must remain deleted after clear()")

        // 4. In-page logout via TradingViewWebSessionManager.persistCookieRecords([]) blocks earlier same-generation in-flight save
        let logoutDir = tempDir.appendingPathComponent("inflight_logout", isDirectory: true)
        try FileManager.default.createDirectory(at: logoutDir, withIntermediateDirectories: true)
        let logoutGate = DeterministicKeyGate(keyData: keyData)
        let logoutVault = CookieVaultStorage(directoryURL: logoutDir, keyDataProvider: {
            await logoutGate.provideKey()
        })
        let manager = TradingViewWebSessionManager(cookieVault: logoutVault)
        let reseedOutcome = await manager.runInitialCookieReseed(timeoutMilliseconds: 500)
        XCTAssertEqual(reseedOutcome, .completedCleanly)

        await logoutGate.arm()
        let staleLoginSave = Task { @MainActor in
            await manager.persistCookieRecords([sessionCookie])
        }
        await logoutGate.waitUntilSuspended()
        // In-page logout occurs while earlier logged-in save is suspended in keyDataProvider()
        await manager.persistCookieRecords([])
        await logoutGate.release()
        await staleLoginSave.value

        let rawLogoutSealedURL = await logoutVault.sealedVaultURL()
        let logoutSealedURL = try XCTUnwrap(rawLogoutSealedURL)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: logoutSealedURL.path),
            "Same-generation in-flight save must never overwrite an in-page logout clear"
        )

        // Re-logging in after in-page logout advances cleanly into the next generation
        await manager.persistCookieRecords([sessionCookie])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: logoutSealedURL.path),
            "Fresh login after in-page logout must persist normally"
        )
    }

    @MainActor
    func testP012EmptyCookiesNeverBlockOffScreenWebViewTeardownAndReseedTokenProtectsReseedFlag() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence_p012_teardown_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let futureExp = Date().timeIntervalSince1970 + 86_400
        let sessionCookie = PersistedWebCookieRecord(
            name: "sessionid",
            value: "tv_teardown_guard_secret",
            domain: ".tradingview.com",
            path: "/",
            expiresEpochSeconds: futureExp,
            isSecure: true,
            isHTTPOnly: true
        )

        let vault = CookieVaultStorage(directoryURL: tempDir, keyDataProvider: { keyData })
        let rawSealedURL = await vault.sealedVaultURL()
        let sealedURL = try XCTUnwrap(rawSealedURL)

        let manager = TradingViewWebSessionManager(
            cookieVault: vault,
            cookieRecordsProvider: { [] },
            idleTeardownDelay: .milliseconds(40),
            cookieFlushDelay: .zero,
            autoLoadInitialRequest: false
        )

        // 1. Direct empty-cookie persistCookiesNow clears vault & advances cookieWriteGeneration
        //    WITHOUT mutating lifecycleGeneration, so teardownWebViewKeepingCookies still reclaims the WebView.
        let wv1 = manager.obtainWebView(
            initialSymbol: "BTC/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        XCTAssertNil(wv1.superview)
        XCTAssertTrue(manager.hasRetainedWebView)
        let reseedTask1 = try XCTUnwrap(manager.reseedTask)
        await reseedTask1.value
        XCTAssertTrue(manager.hasCompletedInitialCookieReseed)

        await manager.persistCookieRecords([sessionCookie])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))

        let lifecycleGenBeforeEmpty = manager.lifecycleGeneration
        let writeGenBeforeEmpty = manager.cookieWriteGeneration
        await manager.persistCookiesNow(expectedGeneration: lifecycleGenBeforeEmpty)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: sealedURL.path),
            "Empty-cookie persistCookiesNow after clean reseed must still wipe sealed vault"
        )
        XCTAssertEqual(
            manager.lifecycleGeneration,
            lifecycleGenBeforeEmpty,
            "Empty-cookie persistCookiesNow must NEVER mutate lifecycleGeneration"
        )
        XCTAssertEqual(
            manager.cookieWriteGeneration,
            writeGenBeforeEmpty &+ 1,
            "Empty-cookie persistCookiesNow must advance cookieWriteGeneration to block stale saves"
        )

        await manager.teardownWebViewKeepingCookies(expectedGeneration: lifecycleGenBeforeEmpty)
        XCTAssertFalse(
            manager.hasRetainedWebView,
            "Off-screen WebView must still be reclaimed by teardownWebViewKeepingCookies after empty-cookie persistCookiesNow"
        )

        // 2. detachFromHost() (empty-cookie flush + idle teardown) still reclaims off-screen WebView.
        let wv2 = manager.obtainWebView(
            initialSymbol: "ETH/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        XCTAssertNil(wv2.superview)
        let reseedTask2 = try XCTUnwrap(manager.reseedTask)
        await reseedTask2.value
        await manager.persistCookieRecords([sessionCookie])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))

        manager.detachFromHost()
        let flushTask = try XCTUnwrap(manager.cookieFlushTask)
        let idleTask = try XCTUnwrap(manager.idleTeardownTask)
        await flushTask.value
        await idleTask.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedURL.path))
        XCTAssertFalse(
            manager.hasRetainedWebView,
            "detachFromHost idle teardown must reclaim off-screen WebView even after empty-cookie flush"
        )

        // 3. handleMemoryWarning() preserves mounted WebView, then reclaims off-screen WebView with empty cookies.
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let wv3 = manager.obtainWebView(
            initialSymbol: "SOL/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        hostView.addSubview(wv3)
        let reseedTask3 = try XCTUnwrap(manager.reseedTask)
        await reseedTask3.value
        await manager.persistCookieRecords([sessionCookie])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))

        manager.handleMemoryWarning()
        XCTAssertNil(manager.idleTeardownTask)
        XCTAssertTrue(manager.hasRetainedWebView, "handleMemoryWarning must never tear down a mounted WebView")

        wv3.removeFromSuperview()
        manager.handleMemoryWarning()
        let memWarningTask = try XCTUnwrap(manager.idleTeardownTask)
        await memWarningTask.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedURL.path))
        XCTAssertFalse(
            manager.hasRetainedWebView,
            "handleMemoryWarning must reclaim off-screen WebView even after empty-cookie persistCookiesNow"
        )

        // 4. flushCookieVaultOnBackground() preserves mounted WebView, then reclaims off-screen WebView with empty cookies.
        let wv4 = manager.obtainWebView(
            initialSymbol: "XAU/USD",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        hostView.addSubview(wv4)
        let reseedTask4 = try XCTUnwrap(manager.reseedTask)
        await reseedTask4.value
        await manager.persistCookieRecords([sessionCookie])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))

        manager.flushCookieVaultOnBackground()
        let mountedBgTask = try XCTUnwrap(manager.backgroundFlushTask)
        await mountedBgTask.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedURL.path))
        XCTAssertTrue(manager.hasRetainedWebView, "flushCookieVaultOnBackground must not tear down a mounted WebView")

        await manager.persistCookieRecords([sessionCookie])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedURL.path))
        wv4.removeFromSuperview()
        manager.flushCookieVaultOnBackground()
        let offscreenBgTask = try XCTUnwrap(manager.backgroundFlushTask)
        await offscreenBgTask.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedURL.path))
        XCTAssertFalse(
            manager.hasRetainedWebView,
            "flushCookieVaultOnBackground must reclaim off-screen WebView even after empty-cookie persistCookiesNow"
        )

        // 5. reseedToken isolates isReseedingCookies when an unwinding stale reseed exits in the same lifecycleGeneration.
        let reseedDir = tempDir.appendingPathComponent("reseed_token", isDirectory: true)
        try FileManager.default.createDirectory(at: reseedDir, withIntermediateDirectories: true)
        // Expired cookie exercises full sealed decrypt + keyDataProvider gate without mutating global WKHTTPCookieStore.
        let expiredCookie = PersistedWebCookieRecord(
            name: "sessionid",
            value: "tv_expired_seed_only",
            domain: ".tradingview.com",
            path: "/",
            expiresEpochSeconds: Date().timeIntervalSince1970 - 60,
            isSecure: true,
            isHTTPOnly: true
        )
        let seedReseedVault = CookieVaultStorage(directoryURL: reseedDir, keyDataProvider: { keyData })
        let seededExpired = await seedReseedVault.save([expiredCookie])
        XCTAssertTrue(seededExpired)

        let gate1 = DeterministicKeyGate(keyData: keyData)
        let gate2 = DeterministicKeyGate(keyData: keyData)
        await gate1.arm()
        await gate2.arm()

        let counter = SequentialInvocationCounter()
        let gatedVault = CookieVaultStorage(directoryURL: reseedDir, keyDataProvider: {
            let callIndex = await counter.next()
            if callIndex == 1 {
                return await gate1.provideKey()
            }
            return await gate2.provideKey()
        })
        let reseedManager = TradingViewWebSessionManager(
            cookieVault: gatedVault,
            autoLoadInitialRequest: false
        )

        let firstReseed = Task { @MainActor in
            await reseedManager.runInitialCookieReseed(timeoutMilliseconds: 5_000)
        }
        await gate1.waitUntilSuspended()
        XCTAssertTrue(reseedManager.isReseedingCookies)

        // Preempt reseed #1 while still suspended in keyDataProvider(), then launch reseed #2 in SAME lifecycleGeneration.
        firstReseed.cancel()
        let secondReseed = Task { @MainActor in
            await reseedManager.runInitialCookieReseed(timeoutMilliseconds: 5_000)
        }
        await gate2.waitUntilSuspended()
        XCTAssertTrue(reseedManager.isReseedingCookies)

        await gate1.release()
        let firstOutcome = await firstReseed.value
        XCTAssertEqual(firstOutcome, .timedOut)
        XCTAssertTrue(
            reseedManager.isReseedingCookies,
            "Unwinding stale reseed from same lifecycleGeneration must NOT clear isReseedingCookies while newer reseed is active"
        )

        await gate2.release()
        let secondOutcome = await secondReseed.value
        XCTAssertEqual(secondOutcome, .completedCleanly)
        XCTAssertFalse(reseedManager.isReseedingCookies)
        XCTAssertTrue(reseedManager.hasCompletedInitialCookieReseed)
    }

    @MainActor
    func testP012RemountDuringInitialCookieReseedRestartsReseedAndPreservesLogoutVaultClear() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence_p012_remount_reseed_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyData = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        // Expired cookie exercises full sealed AES-GCM decrypt + keyDataProvider gate without mutating global WKHTTPCookieStore.
        let expiredCookie = PersistedWebCookieRecord(
            name: "sessionid",
            value: "tv_remount_expired_seed_only",
            domain: ".tradingview.com",
            path: "/",
            expiresEpochSeconds: Date().timeIntervalSince1970 - 60,
            isSecure: true,
            isHTTPOnly: true
        )

        // 1. Same-symbol remount during suspended initial reseed:
        //    obtainWebView(BTC/USDT) -> detachFromHost() -> obtainWebView(BTC/USDT) must restart reseed cleanly,
        //    clear pending/reseeding flags, set hasCompletedInitialCookieReseed == true, and preserve P0-12 logout vault wipe.
        let sameDir = tempDir.appendingPathComponent("same_symbol_remount", isDirectory: true)
        try FileManager.default.createDirectory(at: sameDir, withIntermediateDirectories: true)
        let sameSeedVault = CookieVaultStorage(directoryURL: sameDir, keyDataProvider: { keyData })
        let seededSame = await sameSeedVault.save([expiredCookie])
        XCTAssertTrue(seededSame)
        let rawSameSealedURL = await sameSeedVault.sealedVaultURL()
        let sameSealedURL = try XCTUnwrap(rawSameSealedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sameSealedURL.path))

        let gate1 = DeterministicKeyGate(keyData: keyData)
        let gate2 = DeterministicKeyGate(keyData: keyData)
        await gate1.arm()
        await gate2.arm()
        let sameCounter = SequentialInvocationCounter()
        let sameGatedVault = CookieVaultStorage(directoryURL: sameDir, keyDataProvider: {
            let callIndex = await sameCounter.next()
            if callIndex == 1 {
                return await gate1.provideKey()
            }
            return await gate2.provideKey()
        })
        let sameManager = TradingViewWebSessionManager(
            cookieVault: sameGatedVault,
            cookieRecordsProvider: { [] },
            idleTeardownDelay: .seconds(30),
            cookieFlushDelay: .zero,
            autoLoadInitialRequest: false
        )

        let wv1 = sameManager.obtainWebView(
            initialSymbol: "BTC/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        let reseedTask1 = try XCTUnwrap(sameManager.reseedTask)
        await gate1.waitUntilSuspended()
        XCTAssertTrue(sameManager.isInitialLoadPending)
        XCTAssertTrue(sameManager.isReseedingCookies)
        XCTAssertFalse(sameManager.hasCompletedInitialCookieReseed)

        sameManager.detachFromHost()
        let wv2 = sameManager.obtainWebView(
            initialSymbol: "BTC/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        XCTAssertTrue(wv1 === wv2, "Remount before idle teardown must reuse retained WKWebView")
        sameManager.syncIfNeeded(symbol: "BTC/USDT", timeframe: .h1, isDark: true)
        let reseedTask2 = try XCTUnwrap(sameManager.reseedTask)
        await gate2.waitUntilSuspended()

        await gate1.release()
        await reseedTask1.value
        XCTAssertTrue(
            sameManager.isInitialLoadPending,
            "Superseded reseed unwinding must not clear isInitialLoadPending while restarted reseed is active"
        )
        XCTAssertTrue(
            sameManager.isReseedingCookies,
            "Superseded reseed unwinding must not clear isReseedingCookies while restarted reseed is active"
        )

        await gate2.release()
        await reseedTask2.value
        XCTAssertTrue(
            sameManager.hasCompletedInitialCookieReseed,
            "Same-symbol remount during suspended initial reseed must restart and complete initial cookie reseed"
        )
        XCTAssertFalse(sameManager.isInitialLoadPending)
        XCTAssertFalse(sameManager.isReseedingCookies)

        await sameManager.persistCookieRecords([])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: sameSealedURL.path),
            "In-page sign-out persistCookieRecords([]) must delete sealed vault after same-symbol remount completes reseed"
        )
        await sameManager.teardownWebViewKeepingCookies(
            expectedGeneration: sameManager.lifecycleGeneration,
            persistCookiesFirst: false
        )
        XCTAssertFalse(sameManager.hasRetainedWebView)
        XCTAssertFalse(sameManager.isInitialLoadPending)

        // 2. Cross-symbol remount during suspended initial reseed:
        //    obtainWebView(BTC/USDT) -> detachFromHost() -> obtainWebView(ETH/USDT) must restart reseed for ETH/USDT
        //    instead of bypassing cookies or stranding hasCompletedInitialCookieReseed == false.
        let crossDir = tempDir.appendingPathComponent("cross_symbol_remount", isDirectory: true)
        try FileManager.default.createDirectory(at: crossDir, withIntermediateDirectories: true)
        let crossSeedVault = CookieVaultStorage(directoryURL: crossDir, keyDataProvider: { keyData })
        let seededCross = await crossSeedVault.save([expiredCookie])
        XCTAssertTrue(seededCross)
        let rawCrossSealedURL = await crossSeedVault.sealedVaultURL()
        let crossSealedURL = try XCTUnwrap(rawCrossSealedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: crossSealedURL.path))

        let crossGate1 = DeterministicKeyGate(keyData: keyData)
        let crossGate2 = DeterministicKeyGate(keyData: keyData)
        await crossGate1.arm()
        await crossGate2.arm()
        let crossCounter = SequentialInvocationCounter()
        let crossGatedVault = CookieVaultStorage(directoryURL: crossDir, keyDataProvider: {
            let callIndex = await crossCounter.next()
            if callIndex == 1 {
                return await crossGate1.provideKey()
            }
            return await crossGate2.provideKey()
        })
        let crossManager = TradingViewWebSessionManager(
            cookieVault: crossGatedVault,
            cookieRecordsProvider: { [] },
            idleTeardownDelay: .seconds(30),
            cookieFlushDelay: .zero,
            autoLoadInitialRequest: false
        )

        let wv3 = crossManager.obtainWebView(
            initialSymbol: "BTC/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        let crossTask1 = try XCTUnwrap(crossManager.reseedTask)
        await crossGate1.waitUntilSuspended()
        XCTAssertTrue(crossManager.isInitialLoadPending)
        XCTAssertTrue(crossManager.isReseedingCookies)

        crossManager.detachFromHost()
        let wv4 = crossManager.obtainWebView(
            initialSymbol: "ETH/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        XCTAssertTrue(wv3 === wv4, "Cross-symbol remount before idle teardown must reuse retained WKWebView")
        crossManager.syncIfNeeded(symbol: "ETH/USDT", timeframe: .h1, isDark: true)
        let crossTask2 = try XCTUnwrap(crossManager.reseedTask)
        await crossGate2.waitUntilSuspended()

        await crossGate1.release()
        await crossTask1.value
        XCTAssertTrue(crossManager.isInitialLoadPending)
        XCTAssertTrue(crossManager.isReseedingCookies)

        await crossGate2.release()
        await crossTask2.value
        XCTAssertTrue(
            crossManager.hasCompletedInitialCookieReseed,
            "Cross-symbol remount during suspended initial reseed must complete initial cookie reseed cleanly"
        )
        XCTAssertFalse(crossManager.isInitialLoadPending)
        XCTAssertFalse(crossManager.isReseedingCookies)

        await crossManager.persistCookieRecords([])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: crossSealedURL.path),
            "In-page sign-out persistCookieRecords([]) must delete sealed vault after cross-symbol remount completes reseed"
        )
        await crossManager.teardownWebViewKeepingCookies(
            expectedGeneration: crossManager.lifecycleGeneration,
            persistCookiesFirst: false
        )
        XCTAssertFalse(crossManager.hasRetainedWebView)
        XCTAssertFalse(crossManager.isInitialLoadPending)

        // 3. Mid-reseed syncIfNeeded with a new symbol/timeframe/theme while mounted:
        //    must route through seedCookiesAndLoadInitial (never raw wv.load ahead of cookies)
        //    and finish with hasCompletedInitialCookieReseed == true and clean logout vault deletion.
        let syncDir = tempDir.appendingPathComponent("sync_during_reseed", isDirectory: true)
        try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        let syncSeedVault = CookieVaultStorage(directoryURL: syncDir, keyDataProvider: { keyData })
        let seededSync = await syncSeedVault.save([expiredCookie])
        XCTAssertTrue(seededSync)
        let rawSyncSealedURL = await syncSeedVault.sealedVaultURL()
        let syncSealedURL = try XCTUnwrap(rawSyncSealedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: syncSealedURL.path))

        let syncGate1 = DeterministicKeyGate(keyData: keyData)
        let syncGate2 = DeterministicKeyGate(keyData: keyData)
        await syncGate1.arm()
        await syncGate2.arm()
        let syncCounter = SequentialInvocationCounter()
        let syncGatedVault = CookieVaultStorage(directoryURL: syncDir, keyDataProvider: {
            let callIndex = await syncCounter.next()
            if callIndex == 1 {
                return await syncGate1.provideKey()
            }
            return await syncGate2.provideKey()
        })
        let syncManager = TradingViewWebSessionManager(
            cookieVault: syncGatedVault,
            cookieRecordsProvider: { [] },
            idleTeardownDelay: .seconds(30),
            cookieFlushDelay: .zero,
            autoLoadInitialRequest: false
        )

        let wv5 = syncManager.obtainWebView(
            initialSymbol: "BTC/USDT",
            initialTimeframe: .h1,
            preferDesktop: false,
            isDark: true
        )
        XCTAssertNil(wv5.superview)
        let syncTask1 = try XCTUnwrap(syncManager.reseedTask)
        await syncGate1.waitUntilSuspended()
        XCTAssertTrue(syncManager.isInitialLoadPending)
        XCTAssertTrue(syncManager.isReseedingCookies)

        syncManager.syncIfNeeded(symbol: "SOL/USDT", timeframe: .h4, isDark: false)
        let syncTask2 = try XCTUnwrap(syncManager.reseedTask)
        await syncGate2.waitUntilSuspended()

        await syncGate1.release()
        await syncTask1.value
        XCTAssertTrue(syncManager.isInitialLoadPending)
        XCTAssertTrue(syncManager.isReseedingCookies)

        await syncGate2.release()
        await syncTask2.value
        XCTAssertTrue(
            syncManager.hasCompletedInitialCookieReseed,
            "syncIfNeeded during active initial reseed must route through seedCookiesAndLoadInitial and complete cleanly"
        )
        XCTAssertFalse(syncManager.isInitialLoadPending)
        XCTAssertFalse(syncManager.isReseedingCookies)

        await syncManager.persistCookieRecords([])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: syncSealedURL.path),
            "In-page sign-out persistCookieRecords([]) must delete sealed vault after mid-reseed syncIfNeeded completes"
        )
        await syncManager.teardownWebViewKeepingCookies(
            expectedGeneration: syncManager.lifecycleGeneration,
            persistCookiesFirst: false
        )
        XCTAssertFalse(syncManager.hasRetainedWebView)
        XCTAssertFalse(syncManager.isInitialLoadPending)
    }
}
