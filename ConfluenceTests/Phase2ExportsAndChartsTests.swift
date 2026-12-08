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

    func testTradingViewWebViewHardeningNavigationPolicyAndNoReflowJS() {
        // 30s idle teardown timeout
        XCTAssertEqual(TradingViewWebSessionManager.idleTeardownSeconds, 30.0)

        // Allow TradingView, OAuth sign-in providers, and about:blank
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "https://www.tradingview.com/chart/abc/?symbol=BINANCE:BTCUSDT")),
            .allow
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "https://tradingview.com/")),
            .allow
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")),
            .allow
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "https://appleid.apple.com/auth/authorize")),
            .allow
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "about:blank")),
            .allow
        )

        // External HTTPS links (including lookalike suffix-spoofed hosts) must open externally, not inside WKWebView
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "https://example.com/article")),
            .openExternally
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "https://evil-tradingview.com/login")),
            .openExternally
        )

        // Unsafe or non-HTTPS schemes must be cancelled
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "http://www.tradingview.com/chart/")),
            .cancel
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "file:///etc/passwd")),
            .cancel
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "javascript:alert(1)")),
            .cancel
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: URL(string: "data:text/html,<h1>x</h1>")),
            .cancel
        )
        XCTAssertEqual(
            TradingViewWebSessionManager.navigationDecision(for: nil),
            .cancel
        )

        // Injected JS must avoid layout-thrashing forced reflows & full-subtree observers
        let js = TradingViewWebSessionManager.injectedAugmentationJS
        XCTAssertFalse(js.contains("getBoundingClientRect"), "Injected JS must not force layout reflows via getBoundingClientRect")
        XCTAssertFalse(js.contains("innerText"), "Injected JS must use textContent instead of layout-forcing innerText")
        XCTAssertFalse(js.contains("subtree: true"), "Injected JS must not attach a full-subtree MutationObserver")
        XCTAssertFalse(js.contains("querySelectorAll('div, section, aside')"), "Injected JS must not scan every div/section/aside")
        XCTAssertTrue(js.contains("confluence-tv-augment-style"))
        XCTAssertTrue(js.contains("confluenceBridge"))
    }

    func testBrokerRiskTicketPayloadComputesLotsAndFormatsCopyableFields() {
        let levels = TradeLevels(
            entryLow: 2499.0,
            entryHigh: 2501.0,
            entryMid: 2500.0,
            stopLoss: 2490.0,
            tp1: 2520.0,
            tp2: 2535.0,
            riskPercent: 0.40,
            reward1Percent: 0.80,
            reward2Percent: 1.40,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5,
            isTP2Enabled: false
        )
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Price Action",
            whatHappened: "Aligned structure",
            beginnerPsychology: "Chasing",
            proPsychology: "Accumulating",
            behavioralBadges: [],
            evidence: []
        )
        let sig = TradeSignal(
            id: "ticket-1",
            fingerprint: "ticket-1",
            symbol: "XAU/USD",
            displayName: "Gold",
            marketClass: .metals,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .aPlusInstitutional,
            confidencePercent: 85,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: 1_760_000_000,
            barCloseEpochSeconds: 1_760_000_000,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "Yahoo Finance"
        )
        let ticket = BrokerRiskTicketPayload.build(
            signal: sig,
            activeLevels: levels,
            accountBalance: 10_000,
            riskPercent: 1.0,
            accountCurrency: .usd,
            usdToAccountRate: 1.0,
            contractSpec: InstrumentContractSpec(contractSize: 100.0, pointValue: 1.0),
            isBrokerAdjusted: true
        )
        XCTAssertEqual(ticket.symbol, "XAU/USD")
        XCTAssertEqual(ticket.directionLabel, "LONG")
        XCTAssertEqual(ticket.lotSizeValueText, "0.100")
        XCTAssertEqual(ticket.entryText, "2500.00")
        XCTAssertEqual(ticket.stopLossText, "2490.00")
        XCTAssertEqual(ticket.tp1Text, "2520.00")
        XCTAssertNil(ticket.tp2Text, "TP2 must be omitted when isTP2Enabled == false")
        XCTAssertTrue(ticket.fullTicketText.contains("[Broker-Adjusted]"))
        XCTAssertTrue(ticket.fullTicketText.contains("SL: 2490.00"))
        XCTAssertTrue(ticket.fullTicketText.contains("TP1: 2520.00"))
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

        let csv = BackupArchiveService.buildTrackedJournalCSV(
            entries: [trade],
            takenCanonicalKeys: ["BTC/USDT|1h|strong_signals|long|1760003600"]
        )
        let parsedRows = parseRFC4180CSV(csv)
        XCTAssertEqual(parsedRows.count, 2, "Expected header + 1 data row (preserving embedded newline inside quoted field)")
        guard parsedRows.count == 2 else { return }

        let header = parsedRows[0]
        let row = parsedRows[1]
        XCTAssertEqual(header.count, 46)
        XCTAssertEqual(row.count, 46)
        XCTAssertEqual(header[45], "user_took_trade")
        XCTAssertEqual(row[45], "true")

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
}
