import Foundation
import XCTest
@testable import Confluence
import SignalEngine

final class Phase2ExportsAndChartsTests: XCTestCase {

    // MARK: - 2.1 TradingView Cold-Start Symbol Override & Sync Key Deduplication

    @MainActor
    func testTradingViewColdStartSyncURLOverridesSavedSymbolWhilePreservingLayoutPath() {
        let savedURL = URL(string: "https://www.tradingview.com/chart/Layout99Z/?symbol=BINANCE%3ABTCUSDT&interval=60")!
        let coldStartURL = TradingViewWebSessionManager.buildSyncURL(
            symbol: "MSFT",
            timeframe: .m30,
            existingURL: savedURL,
            isDark: true
        )

        XCTAssertEqual(coldStartURL.host, "www.tradingview.com")
        XCTAssertEqual(coldStartURL.path, "/chart/Layout99Z")
        let components = URLComponents(url: coldStartURL, resolvingAgainstBaseURL: false)
        let queryMap = Dictionary(
            uniqueKeysWithValues: (components?.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let val = item.value else { return nil }
                return (item.name, val)
            }
        )
        XCTAssertEqual(queryMap["symbol"], "NASDAQ:MSFT")
        XCTAssertEqual(queryMap["interval"], "30")
        XCTAssertEqual(queryMap["theme"], "dark")

        let k1 = TradingViewWebSessionManager.syncKey(for: "MSFT", timeframe: .m30)
        let k2 = TradingViewWebSessionManager.syncKey(for: "MSFT", timeframe: .h1)
        XCTAssertEqual(k1, "NASDAQ:MSFT|30")
        XCTAssertNotEqual(k1, k2)
    }

    // MARK: - 2.3 45-Column Tracked Journal CSV & RFC-4180 Quoting

    func testTrackedJournalCSVHas45ColumnsPreservesFirst24AndQuotesRFC4180() {
        let now: TimeInterval = 1_760_010_000
        let forensics = JournalForensicsPayload(
            canonicalKey: "BTC/USDT|1h|strong_signals|long|1760003600",
            dataProvider: "Binance Vision",
            regime: .trending,
            killzone: .newYork,
            htfBias: .long,
            fillSlippageR: 0.025,
            frictionCostR: 0.04,
            signalRationale: "Thesis with, comma, \"quotes\",\nand newline + key sk-testsecret1234567890abcd",
            confirmingStrategies: ["ict_bos", "candle_bullish_engulfing"],
            opposingStrategies: ["momentum_rsi_divergence"],
            strategyVotes: [
                StrategyVote(strategyID: "ict_bos", pillar: StrategyPillar.structureICT.rawValue, vote: "confirm", weight: 1.25, detail: "BOS"),
                StrategyVote(strategyID: "momentum_rsi_divergence", pillar: StrategyPillar.momentum.rawValue, vote: "oppose", weight: 0.2, detail: "Div")
            ],
            rejectionDetails: [],
            suppressedReasons: [],
            trapVetoKey: "BTC/USDT|1h|Bull Trap|1760003600",
            fillTriggerType: "closed_bar_zone_fill",
            fillCandleTimestamp: now - 3_600,
            mfeR: 3.40,
            maeR: -0.35,
            barsHeld: 4,
            exitTriggerType: "closed_bar_tp2",
            exitCandleTimestamp: now,
            exitCandleOHLC: "O:101.00000 H:107.50000 L:100.50000 C:107.20000",
            exitReason: "Target 2 reached (50/50 blended TP1+TP2)"
        )
        let trade = TrackedJournalTrade(
            id: "csv-45-test-1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTP2,
            score: 84.5,
            signalBarTimestamp: now - 7_200,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 100.05,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 107.0,
            isTP2Enabled: true,
            currentPrice: 107.2,
            livePnLPercent: 5.4,
            liveRMultiple: 2.71,
            realizedR: 2.71,
            isWinLocked: true,
            orderFlowStatus: "aligned",
            createdAt: now - 7_190,
            filledAt: now - 3_600,
            tp1HitAt: now - 1_800,
            closedAt: now,
            filterReason: "None, \"quoted\"",
            matchedStrategyIDs: ["ict_bos", "candle_bullish_engulfing"],
            forensics: forensics
        )

        let csv = BackupArchiveService.buildTrackedJournalCSV(entries: [trade])
        let parsedRows = parseRFC4180CSV(csv)
        XCTAssertEqual(parsedRows.count, 2, "Expected header + 1 data row (preserving embedded newline inside quoted field)")
        guard parsedRows.count == 2 else { return }

        let header = parsedRows[0]
        let row = parsedRows[1]
        XCTAssertEqual(header.count, 45)
        XCTAssertEqual(row.count, 45)

        let expectedFirst24 = [
            "id", "section", "symbol", "market", "timeframe", "direction", "status", "score",
            "entry_low", "entry_high", "entry_price", "fill_price", "stop_loss", "tp1", "tp2",
            "current_price", "live_pnl_pct", "live_r", "realized_r", "order_flow_status",
            "filter_reason", "created_at", "filled_at", "closed_at"
        ]
        XCTAssertEqual(Array(header.prefix(24)), expectedFirst24)

        // Spot-check forensic columns 25–45 & secret redaction
        XCTAssertEqual(row[24], "Binance Vision")
        XCTAssertEqual(row[26], "trending")
        XCTAssertEqual(row[27], "newYork")
        XCTAssertEqual(row[28], "long")
        XCTAssertTrue(row[29].contains("Thesis with, comma, \"quotes\",\nand newline"))
        XCTAssertFalse(row[29].contains("sk-testsecret"), "SecretRedactor must scrub secrets from CSV fields")
        XCTAssertEqual(row[30], "ict_bos;candle_bullish_engulfing")
        XCTAssertEqual(row[31], "momentum_rsi_divergence")
        XCTAssertTrue(row[32].contains("ict_bos:structure_ict:confirm:1.25"))
        XCTAssertEqual(row[34], "BTC/USDT|1h|Bull Trap|1760003600")
        XCTAssertEqual(row[35], "closed_bar_zone_fill")
        XCTAssertEqual(row[39], "3.400")
        XCTAssertEqual(row[40], "-0.350")
        XCTAssertEqual(row[41], "4")
        XCTAssertEqual(row[42], "closed_bar_tp2")
        XCTAssertTrue(row[43].contains("O:101.00000"))
        XCTAssertEqual(row[44], "Target 2 reached (50/50 blended TP1+TP2)")
    }

    // MARK: - 2.3 AntigravityDiagnosticBundle Schema v2 & Markdown Report

    @MainActor
    func testDiagnosticBundleExportsSchemaVersion2WithJournalForensicsAndSections() throws {
        let store = ConfluenceDataStore(inMemory: true)
        let diagStore = DiagnosticLogStore(store: store)
        let now: TimeInterval = 1_760_020_000
        let emptyCalibration = PassiveOutcomeEvaluator.summarize(records: [])

        let feed = FeedHealthEntry(
            name: "Binance Vision",
            healthy: true,
            latencyMs: 85,
            detail: "OK",
            successCount: 12,
            failureCount: 0,
            fallbackCount: 0,
            lastLatencyMs: 85,
            droppedFormingBars: 1,
            closedBarCount: 250
        )
        let journalRow = TrackedJournalTrade(
            id: "diag-j-1",
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .short,
            section: .strongSignals,
            status: .winTP1,
            score: 79.0,
            signalBarTimestamp: now - 7_200,
            entryZoneLow: 3000,
            entryZoneHigh: 3010,
            entryPrice: 3005,
            fillPrice: 3005,
            stopLoss: 3060,
            target1: 2895,
            target2: 2800,
            currentPrice: 2895,
            realizedR: 1.96,
            isWinLocked: true,
            createdAt: now - 7_190,
            filledAt: now - 3_600,
            closedAt: now,
            forensics: JournalForensicsPayload(
                dataProvider: "Binance Vision",
                regime: .trending,
                mfeR: 2.1,
                maeR: -0.2,
                barsHeld: 3,
                exitTriggerType: "closed_bar_tp1",
                exitReason: "Target 1 reached"
            )
        )
        let suppressed = SuppressedSignalEvent(
            symbol: "SOL/USDT",
            timeframe: .h1,
            direction: .long,
            section: .trapAlerts,
            reason: "Rejected stale trap (age > 2x 1h)"
        )

        let url = try XCTUnwrap(
            diagStore.exportAntigravityJSONFile(
                appVersion: "2.1.0",
                appBuild: "7",
                feedHealth: [feed],
                calibration: emptyCalibration,
                strategyBreakdowns: [],
                tradeLedger: [],
                trapLogs: [],
                crashLogs: [],
                suppressedSignals: [suppressed],
                timestampInvariantViolations: 2,
                journalForensics: [journalRow]
            )
        )
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(AntigravityDiagnosticBundle.self, from: data)

        XCTAssertEqual(bundle.schemaVersion, 2)
        XCTAssertEqual(bundle.feedHealth.count, 1)
        XCTAssertEqual(bundle.journalForensics.count, 1)
        XCTAssertEqual(bundle.journalForensics.first?.id, "diag-j-1")
        XCTAssertEqual(bundle.journalForensics.first?.forensics?.barsHeld, 3)
        XCTAssertEqual(bundle.suppressedSignals.count, 1)
        XCTAssertEqual(bundle.timestampInvariantViolations, 2)

        let markdown = diagStore.buildAntigravityMarkdownReport(
            appVersion: "2.1.0",
            appBuild: "7",
            feedHealth: [feed],
            calibration: emptyCalibration,
            strategyBreakdowns: [],
            tradeLedger: [],
            trapLogs: [],
            crashLogs: [],
            suppressedSignals: [suppressed],
            timestampInvariantViolations: 2,
            journalForensics: [journalRow]
        )
        XCTAssertTrue(markdown.contains("**Schema Version:** 2"))
        XCTAssertTrue(markdown.contains("## Feed Health"))
        XCTAssertTrue(markdown.contains("## Journal Forensics (1)"))
        XCTAssertTrue(markdown.contains("ETH/USDT"))
        XCTAssertTrue(markdown.contains("## Suppressed Signals (1)"))
    }

    // MARK: - Minimal RFC-4180 CSV Parser Helper

    private func parseRFC4180CSV(_ csv: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let scalars = Array(csv.unicodeScalars)
        var i = 0

        while i < scalars.count {
            let s = scalars[i]
            if inQuotes {
                if s == "\"" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.unicodeScalars.append(s)
                }
            } else {
                if s == "\"" {
                    inQuotes = true
                } else if s == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if s == "\r" {
                    if i + 1 < scalars.count && scalars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                } else if s == "\n" {
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.unicodeScalars.append(s)
                }
            }
            i += 1
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }
        return rows
    }

    // MARK: - 3.3 FullScreenChartSheet Load-Guard FSM Regression

    @MainActor
    func testChartLoadGenerationGuardPreventsStaleBeginLoadAndStrandedLoadingFlags() throws {
        func makeClosedCandles(count: Int, timeframe: Timeframe, startEpoch: TimeInterval) -> [Candle] {
            let step = timeframe.seconds
            return (0..<count).map { idx in
                let open = startEpoch + Double(idx) * step
                let close = open + step
                let base = 100.0 + Double(idx) * 0.25
                return Candle(
                    openTimeEpochSeconds: open,
                    closeTimeEpochSeconds: close,
                    open: base,
                    high: base + 1.0,
                    low: base - 1.0,
                    close: base + 0.5,
                    volume: 100.0,
                    isClosed: true
                )
            }
        }

        let initial1H = makeClosedCandles(count: 120, timeframe: .h1, startEpoch: 1_760_000_000)
        let candles4H = makeClosedCandles(count: 120, timeframe: .h4, startEpoch: 1_760_000_000)
        let session = ChartSessionController(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            initialCandles: initial1H
        )
        var loadGuard = ChartLoadGenerationGuard()

        // 1. Counterexample #1 (.levels -> .tradingView -> .levels):
        //    Cancelled queued loadTask(gen=1) must NEVER call beginInitialLoad or strand isLoadingInitial.
        let token1 = try XCTUnwrap(
            loadGuard.prepareInitialLoad(session: session, isNativeLevelsActive: true, hasCoordinator: true)
        )
        XCTAssertEqual(token1.loadGeneration, 1)
        XCTAssertFalse(session.isLoadingInitial)

        // Switch to TradingView cancels queued task & bumps generation (1 -> 2), then switch back to Levels.
        loadGuard.invalidateAll(session: session)
        XCTAssertEqual(loadGuard.loadGeneration, 2)
        XCTAssertFalse(session.isLoadingInitial)

        // Cancelled stale token1 executes its MainActor turn after returning to Levels.
        XCTAssertFalse(
            loadGuard.beginInitialLoadIfCurrent(
                token: token1,
                isCancelled: true,
                isNativeLevelsActive: true,
                hasCoordinator: true,
                session: session,
                timeframe: .h1
            ),
            "Cancelled stale load token must be rejected BEFORE beginInitialLoad"
        )
        XCTAssertFalse(
            loadGuard.beginInitialLoadIfCurrent(
                token: token1,
                isCancelled: false,
                isNativeLevelsActive: true,
                hasCoordinator: true,
                session: session,
                timeframe: .h1
            ),
            "Superseded load token must be rejected BEFORE beginInitialLoad even if not marked cancelled"
        )
        loadGuard.cleanupInitialLoadIfNeeded(token: token1, didFinish: false, session: session)
        XCTAssertFalse(session.isLoadingInitial, "isLoadingInitial must not be stranded after stale token unwind")
        XCTAssertEqual(session.closedCandles.count, 120)

        // Live quote ingestion must remain unblocked (isLoadingInitial == false).
        let liveEpoch = (initial1H.last?.closeTimeEpochSeconds ?? 1_760_500_000) + 60.0
        let forming = session.ingestLiveQuote(
            LivePriceQuote(
                symbol: "BTC/USDT",
                price: 135.0,
                asOfEpochSeconds: liveEpoch,
                sourceLabel: "Binance Vision WS",
                isStreaming: true
            )
        )
        XCTAssertNotNil(forming, "Live quote ingestion must remain active when isLoadingInitial is false")

        // 2. Counterexample #2 (Rapid TF switch 1H -> 4H where gen=B completes before cancelled gen=A runs):
        let token1H = try XCTUnwrap(
            loadGuard.prepareInitialLoad(session: session, isNativeLevelsActive: true, hasCoordinator: true)
        )
        loadGuard.invalidateForTimeframeChange(session: session, isNativeLevelsActive: true)
        session.timeframe = .h4
        let token4H = try XCTUnwrap(
            loadGuard.prepareInitialLoad(session: session, isNativeLevelsActive: true, hasCoordinator: true)
        )

        XCTAssertTrue(
            loadGuard.beginInitialLoadIfCurrent(
                token: token4H,
                isCancelled: false,
                isNativeLevelsActive: true,
                hasCoordinator: true,
                session: session,
                timeframe: .h4
            )
        )
        XCTAssertTrue(session.isLoadingInitial)
        XCTAssertTrue(
            loadGuard.canCommitInitialLoad(
                token: token4H,
                isCancelled: false,
                isNativeLevelsActive: true,
                expectedTimeframe: .h4,
                currentTimeframe: session.timeframe
            )
        )
        session.finishInitialLoad(candles: candles4H)
        loadGuard.cleanupInitialLoadIfNeeded(token: token4H, didFinish: true, session: session)
        XCTAssertFalse(session.isLoadingInitial)
        XCTAssertEqual(session.timeframe, .h4)

        // Cancelled earlier 1H task runs AFTER 4H finished -> must be a complete no-op.
        XCTAssertFalse(
            loadGuard.beginInitialLoadIfCurrent(
                token: token1H,
                isCancelled: true,
                isNativeLevelsActive: true,
                hasCoordinator: true,
                session: session,
                timeframe: .h1
            )
        )
        loadGuard.cleanupInitialLoadIfNeeded(token: token1H, didFinish: false, session: session)
        XCTAssertFalse(session.isLoadingInitial)
        XCTAssertEqual(session.timeframe, .h4)
        XCTAssertEqual(session.closedCandles.count, candles4H.count)

        // 3. Post-beginInitialLoad raw cancellation (e.g., URLError(.cancelled) or cancelled return while
        //    generation is still current) ALWAYS resets isLoadingInitial via guaranteed cleanup.
        let tokenCancelledInFlight = try XCTUnwrap(
            loadGuard.prepareInitialLoad(session: session, isNativeLevelsActive: true, hasCoordinator: true)
        )
        XCTAssertTrue(
            loadGuard.beginInitialLoadIfCurrent(
                token: tokenCancelledInFlight,
                isCancelled: false,
                isNativeLevelsActive: true,
                hasCoordinator: true,
                session: session,
                timeframe: .h4
            )
        )
        XCTAssertTrue(session.isLoadingInitial)
        XCTAssertFalse(
            loadGuard.canCommitInitialLoad(
                token: tokenCancelledInFlight,
                isCancelled: true,
                isNativeLevelsActive: true,
                expectedTimeframe: .h4,
                currentTimeframe: session.timeframe
            )
        )
        loadGuard.cleanupInitialLoadIfNeeded(
            token: tokenCancelledInFlight,
            didFinish: false,
            session: session
        )
        XCTAssertFalse(
            session.isLoadingInitial,
            "Current-generation cancelled initial load must always call failInitialLoad()"
        )

        // 4. Older-page pre-beginOlderPageLoad guard, onDisappear dual-generation bump, and stale cleanup isolation.
        let olderCancelled = loadGuard.reserveOlderPageToken()
        XCTAssertFalse(
            loadGuard.beginOlderPageLoadIfCurrent(
                token: olderCancelled,
                isCancelled: true,
                isNativeLevelsActive: true,
                expectedTimeframe: .h4,
                session: session
            ),
            "Cancelled queued older-page task must be rejected BEFORE beginOlderPageLoad"
        )
        XCTAssertFalse(session.isLoadingOlder)

        let olderActive = loadGuard.reserveOlderPageToken()
        XCTAssertTrue(
            loadGuard.beginOlderPageLoadIfCurrent(
                token: olderActive,
                isCancelled: false,
                isNativeLevelsActive: true,
                expectedTimeframe: .h4,
                session: session
            )
        )
        XCTAssertTrue(session.isLoadingOlder)

        // Stale older token cleanup must NOT clear the active older-page load.
        loadGuard.cleanupOlderPageLoadIfNeeded(token: olderCancelled, didFinish: false, session: session)
        XCTAssertTrue(session.isLoadingOlder)

        // Simulated onDisappear invalidates BOTH generations and clears both loading flags.
        let loadGenBeforeDisappear = loadGuard.loadGeneration
        let olderGenBeforeDisappear = loadGuard.olderPageGeneration
        loadGuard.invalidateAll(session: session)
        XCTAssertEqual(loadGuard.loadGeneration, loadGenBeforeDisappear &+ 1)
        XCTAssertEqual(loadGuard.olderPageGeneration, olderGenBeforeDisappear &+ 1)
        XCTAssertFalse(session.isLoadingInitial)
        XCTAssertFalse(session.isLoadingOlder)
        XCTAssertFalse(
            loadGuard.canCommitOlderPageLoad(
                token: olderActive,
                isCancelled: false,
                isNativeLevelsActive: true,
                expectedTimeframe: .h4,
                currentTimeframe: session.timeframe
            )
        )

        // Current-generation older-page load cancelled mid-flight still resets isLoadingOlder via cleanup.
        let olderRawCancel = loadGuard.reserveOlderPageToken()
        XCTAssertTrue(
            loadGuard.beginOlderPageLoadIfCurrent(
                token: olderRawCancel,
                isCancelled: false,
                isNativeLevelsActive: true,
                expectedTimeframe: .h4,
                session: session
            )
        )
        XCTAssertTrue(session.isLoadingOlder)
        loadGuard.cleanupOlderPageLoadIfNeeded(token: olderRawCancel, didFinish: false, session: session)
        XCTAssertFalse(
            session.isLoadingOlder,
            "Current-generation cancelled older-page load must always call failOlderPageLoad()"
        )
    }
}
