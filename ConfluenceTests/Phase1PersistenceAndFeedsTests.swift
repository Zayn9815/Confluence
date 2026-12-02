import Foundation
import os
import SwiftData
import XCTest
@testable import Confluence
import SignalEngine

private final class StubPhase1HTTPTransport: HTTPTransport, Sendable {
    private let handler: @Sendable (URLRequest) throws -> HTTPResponseData
    private let requestedURLsLock = OSAllocatedUnfairLock<[String]>(initialState: [])

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponseData) {
        self.handler = handler
    }

    var requestedURLs: [String] {
        requestedURLsLock.withLock { $0 }
    }

    func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
        let urlStr = request.url?.absoluteString ?? ""
        requestedURLsLock.withLock { $0.append(urlStr) }
        return try handler(request)
    }

    func estimatedClockSkewSeconds() async -> TimeInterval { 0 }
}

final class Phase1PersistenceAndFeedsTests: XCTestCase {
    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval = 3600,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 100.0
    ) -> Candle {
        Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + step,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            isClosed: true
        )
    }

    private func makeSignal(
        id: String,
        symbol: String,
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        confidence: Double = 78.0,
        barOpen: TimeInterval,
        entryMid: Double = 100.0,
        stopLoss: Double = 98.0,
        tp1: Double = 104.0,
        tp2: Double = 107.0
    ) -> TradeSignal {
        let risk = abs(entryMid - stopLoss)
        let r1 = abs(tp1 - entryMid)
        let r2 = abs(tp2 - entryMid)
        let levels = TradeLevels(
            entryLow: entryMid - 0.2,
            entryHigh: entryMid + 0.2,
            entryMid: entryMid,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            riskPercent: (risk / entryMid) * 100.0,
            reward1Percent: (r1 / entryMid) * 100.0,
            reward2Percent: (r2 / entryMid) * 100.0,
            riskRewardRatio: r1 / max(risk, 1e-9),
            tp2RiskRewardRatio: r2 / max(risk, 1e-9),
            isTP2Enabled: true
        )
        let psych = PsychologyReport(
            signalCategory: category,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: "Fixture",
            whatHappened: "Fixture",
            beginnerPsychology: "B",
            proPsychology: "P",
            behavioralBadges: [],
            evidence: []
        )
        let bar = makeBar(openTime: barOpen, step: timeframe.seconds, open: entryMid, high: entryMid + 0.3, low: entryMid - 0.3, close: entryMid)
        return TradeSignal(
            id: id,
            fingerprint: id,
            symbol: symbol,
            displayName: symbol,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: .h4,
            category: category,
            direction: direction,
            tier: .highConviction,
            confidencePercent: confidence,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: barOpen + timeframe.seconds,
            barCloseEpochSeconds: barOpen + timeframe.seconds,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            recentCandles: [bar],
            dataProvider: "Fixture"
        )
    }

    // MARK: - 1. On-Disk SwiftData 13-Table Additive Upgrade & forensicsJSON Persistence

    @MainActor
    func testOnDisk13TableSwiftDataUpgradePersistsForensicsAndQuarantineWithoutStoreQuarantine() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_v21_upgrade_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("confluence_13table.store")

        let base: TimeInterval = 1_760_000_000
        let forensics = JournalForensicsPayload(
            quarantineReason: nil,
            canonicalKey: "BTC/USDT|1H|STRONG_SIGNAL|LONG|\(Int(base))",
            trapKey: nil,
            dataProvider: "Binance Vision",
            regime: .trending,
            fillSlippageR: -0.04,
            mfeR: 2.15,
            maeR: -0.35,
            barsHeld: 4,
            exitReason: "TP1_BE_LOCK"
        )
        let tracked = TrackedJournalTrade(
            id: "journal-persist-1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTP1,
            score: 82.0,
            signalBarTimestamp: base,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 99.92,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 107.0,
            currentPrice: 99.92,
            liveRMultiple: 0.96,
            realizedR: 0.96,
            isWinLocked: true,
            createdAt: base + 3600,
            filledAt: base + 3700,
            tp1HitAt: base + 7200,
            closedAt: base + 10_800,
            isLookaheadQuarantined: false,
            canonicalKey: forensics.canonicalKey,
            fillSlippageR: -0.04,
            forensics: forensics
        )

        // Write on disk and release store
        do {
            let store1 = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL)
            XCTAssertFalse(store1.didQuarantineCorruptStore)
            let violations = store1.upsertTrackedJournalEntry(tracked)
            XCTAssertTrue(violations.isEmpty, "Valid trade write must produce 0 invariant violations, got: \(violations)")
        }

        // Reopen existing 13-table SQLite file cleanly
        do {
            let store2 = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL)
            XCTAssertFalse(store2.didQuarantineCorruptStore, "Existing 13-table SQLite store MUST upgrade cleanly with zero quarantine")
            let loaded = store2.loadTrackedJournalEntries()
            XCTAssertEqual(loaded.count, 1)
            let row = try XCTUnwrap(loaded.first)
            XCTAssertEqual(row.id, "journal-persist-1")
            XCTAssertEqual(row.canonicalKey, forensics.canonicalKey)
            XCTAssertEqual(row.fillSlippageR ?? 0, -0.04, accuracy: 1e-6)
            XCTAssertEqual(row.forensics?.mfeR ?? 0, 2.15, accuracy: 1e-6)
            XCTAssertEqual(row.forensics?.maeR ?? 0, -0.35, accuracy: 1e-6)
            XCTAssertEqual(row.forensics?.barsHeld, 4)
            XCTAssertEqual(row.forensics?.exitReason, "TP1_BE_LOCK")
            XCTAssertFalse(row.isLookaheadQuarantined)
        }
    }

    // MARK: - 2. Quarantine Migration, Fail-Closed Timestamps, Direction Conflicts, Pre-TP1 Blocking & Linked Trap SL

    @MainActor
    func testLookaheadQuarantineMigrationAndFailClosedTimestampRejection() throws {
        let store = ConfluenceDataStore(inMemory: true)
        let suiteName = "confluence.test.quarantine.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base: TimeInterval = 1_760_000_000
        // Seed a legacy lookahead trap row directly via allowQuarantinedWrite (simulating pre-v2.1 DB row)
        let legacyLookaheadTrap = TrackedJournalTrade(
            id: "legacy-trap-lookahead",
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .short,
            section: .trapAlerts,
            status: .loss,
            score: 65.0,
            signalBarTimestamp: base,
            entryZoneLow: 3000,
            entryZoneHigh: 3010,
            entryPrice: 3005,
            fillPrice: 3005,
            stopLoss: 3050,
            target1: 2915,
            target2: 2825,
            currentPrice: 3050,
            realizedR: -1.07,
            createdAt: base + 14_400, // 4h after trigger (> 2*1H)
            filledAt: base + 14_400,
            closedAt: base + 14_400
        )
        // Fail-closed invariant check rejects timestamp inversion on normal write
        var invertedRow = legacyLookaheadTrap
        invertedRow.id = "bad-inverted"
        invertedRow.filledAt = base + 3600 // 3h before createdAt!
        XCTAssertFalse(store.upsertTrackedJournalEntry(invertedRow).isEmpty, "Inverted timestamp write MUST be rejected fail-closed")

        // Persist the legacy stale trap row simulating pre-v2.1 data, then init coordinator to trigger migration
        _ = store.upsertTrackedJournalEntry(legacyLookaheadTrap, allowQuarantinedWrite: true)

        let coordinator = SignalJournalCoordinator(store: store, defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: SignalJournalCoordinator.quarantineMigrationDefaultsKey))
        let migrated = try XCTUnwrap(coordinator.allEntries.first { $0.id == "legacy-trap-lookahead" })
        XCTAssertTrue(migrated.isLookaheadQuarantined)
        XCTAssertNotNil(migrated.quarantineReason)
        // Excluded from section stats
        XCTAssertEqual(coordinator.stat(for: .trapAlerts).totalResolved, 0)
    }

    @MainActor
    func testDirectionConflictsPreTP1DuplicateRuleAndLinkedTrapInvalidation() async {
        let store = ConfluenceDataStore(inMemory: true)
        let suiteName = "confluence.test.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coordinator = SignalJournalCoordinator(store: store, defaults: defaults)

        let base: TimeInterval = 1_760_000_000

        // 1. Direction conflict with spread < 15 -> BOTH demoted to .weakSignal (chop)
        let long76 = makeSignal(id: "c-l", symbol: "BTC/USDT", direction: .long, confidence: 76, barOpen: base)
        let short70 = makeSignal(id: "c-s", symbol: "BTC/USDT", direction: .short, confidence: 70, barOpen: base, entryMid: 100, stopLoss: 102, tp1: 96, tp2: 93)
        let chopResolved = coordinator.resolveDirectionConflicts([long76, short70])
        XCTAssertTrue(chopResolved.allSatisfy { $0.category == .weakSignal }, "Opposing signals with spread < 15 must both demote to .weakSignal")
        XCTAssertGreaterThanOrEqual(coordinator.suppressedSignals.count, 2)

        // 2. Direction conflict with spread >= 15 -> stronger survives, weaker suppressed
        let long88 = makeSignal(id: "c-l2", symbol: "SOL/USDT", direction: .long, confidence: 88, barOpen: base)
        let short65 = makeSignal(id: "c-s2", symbol: "SOL/USDT", direction: .short, confidence: 65, barOpen: base, entryMid: 100, stopLoss: 102, tp1: 96, tp2: 93)
        let dominantResolved = coordinator.resolveDirectionConflicts([long88, short65])
        XCTAssertEqual(dominantResolved.count, 1)
        XCTAssertEqual(dominantResolved.first?.direction, .long)

        // 3. Pre-TP1-only Rule 2: an active .winTrackingTP2 runner does NOT block a fresh STRONG_SIGNAL on a newer bar
        let runner = TrackedJournalTrade(
            id: "runner-1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTrackingTP2,
            score: 80,
            signalBarTimestamp: base,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 100.0,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 107.0,
            currentPrice: 105.0,
            isWinLocked: true,
            createdAt: base + 3600,
            filledAt: base + 3700,
            tp1HitAt: base + 7200
        )
        _ = store.upsertTrackedJournalEntry(runner)
        coordinator.loadFromStore()

        let freshSig = makeSignal(id: "fresh-strong-2", symbol: "BTC/USDT", direction: .long, confidence: 82, barOpen: base + 7200, entryMid: 105.0, stopLoss: 103.0, tp1: 109.0, tp2: 112.0)
        let captured = coordinator.captureFromScan(
            signals: [freshSig],
            traps: [],
            candlesBySymbol: ["BTC/USDT": [makeBar(openTime: base + 7200, step: 3600, open: 105, high: 105.5, low: 104.8, close: 105.1)]],
            livePrices: ["BTC/USDT": 105.1],
            timeframe: .h1,
            now: base + 10_800
        )
        XCTAssertEqual(captured, 1, ".winTrackingTP2 runner must NEVER block a fresh STRONG_SIGNAL on a newer bar")

        // 4. Linked TRAP_ALERT hitting SL forces its parent TrapLogEntry to .invalidated
        let trap = BehavioralTrap(
            id: "trap-link-1",
            symbol: "ETH/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 3000,
            extremePrice: 3030,
            triggerBarIndex: 1,
            triggerEpochSeconds: base + 3600,
            state: .active,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.7,
            detail: "Sweep",
            computedScore: 74,
            alignedPillarCount: 3
        )
        let trapKey = "\(trap.symbol)|\(Timeframe.h1.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
        let trapBars = [
            makeBar(openTime: base, step: 3600, open: 2990, high: 3005, low: 2980, close: 2995),
            makeBar(openTime: base + 3600, step: 3600, open: 2995, high: 3030, low: 2985, close: 2992)
        ]
        store.upsertTrapLog(trap: trap, timeframe: .h1, positioningContext: "OKX", candles: trapBars, postTrapOutcome: .pending)
        let linkedTrade = TrackedJournalTrade(
            id: "trap-trade-linked-1",
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .short,
            section: .trapAlerts,
            status: .live,
            score: 74,
            signalBarTimestamp: base + 3600,
            entryZoneLow: 2995,
            entryZoneHigh: 3005,
            entryPrice: 3000,
            fillPrice: 3000,
            stopLoss: 3040,
            target1: 2920,
            target2: 2860,
            currentPrice: 3000,
            createdAt: base + 7200,
            filledAt: base + 7250,
            trapKey: trapKey
        )
        _ = store.upsertTrackedJournalEntry(linkedTrade)
        coordinator.loadFromStore()

        let slBar = makeBar(openTime: base + 7200, step: 3600, open: 3005, high: 3055, low: 2998, close: 3050)
        await coordinator.reconcileClosedCandles(
            candlesBySymbol: ["ETH/USDT": trapBars + [slBar]],
            candlesTimeframe: .h1,
            livePrices: ["ETH/USDT": 3050],
            now: base + 10_800
        )
        let updatedTrap = store.fetchTrapLogs(limit: 10).first { $0.trapKey == trapKey }
        XCTAssertEqual(updatedTrap?.postTrapOutcome, .invalidated, "Linked TRAP_ALERT SL hit must force parent TrapLogEntry to .invalidated")
    }

    // MARK: - 3. Legacy Provider Decoding, SPY/QQQ Direct Yahoo Routing & Yahoo 30m Forming-Bar Hygiene

    func testLegacyTwelveDataPreferencesDecodeSilentlyToAuto() throws {
        let tradFiDecoded = try JSONDecoder().decode(TradFiProviderPreference.self, from: Data("\"Twelve Data\"".utf8))
        XCTAssertEqual(tradFiDecoded, .auto)

        let cryptoDecoded = try JSONDecoder().decode(CryptoExchangePreference.self, from: Data("\"Twelve Data\"".utf8))
        XCTAssertEqual(cryptoDecoded, .auto)
    }

    func testSPYRoutesDirectlyToYahooWithoutBiquoteFallbackWarningAndStripsTrailingQuote() async throws {
        let spy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "SPY"))
        XCTAssertNil(spy.biquoteSymbol, "SPY must have nil biquoteSymbol to route directly to Yahoo")

        // Yahoo 30m response with 2 closed bars (14:00, 14:30), 1 forming bar (15:00), plus Yahoo's trailing unaligned live quote tick (15:17)
        let base: TimeInterval = 1_760_018_400 // aligned to 30m (1800s)
        let serverNow = base + 3600 + 1020     // 15:17 UTC (inside 15:00..15:30 forming bar)
        let yahooJSON = """
        {
          "chart": {
            "result": [
              {
                "timestamp": [\(Int(base)), \(Int(base + 1800)), \(Int(base + 3600)), \(Int(serverNow))],
                "indicators": {
                  "quote": [
                    {
                      "open": [550.0, 551.0, 552.0, 552.4],
                      "high": [551.5, 552.5, 553.0, 552.6],
                      "low": [549.5, 550.5, 551.8, 552.2],
                      "close": [551.0, 552.0, 552.5, 552.5],
                      "volume": [100000, 110000, 45000, 1000]
                    }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let parsed = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: yahooJSON,
            timeframe: .m30,
            marketClass: .indices,
            serverNowEpochSeconds: serverNow
        )
        let sanitized = CandleHygieneEngine.sanitize(
            rawCandles: parsed,
            symbol: "SPY",
            marketClass: .indices,
            timeframe: .m30,
            providerName: "Yahoo Finance",
            serverNowEpochSeconds: serverNow,
            enforceMinimumBars: false,
            asset: spy
        )
        XCTAssertEqual(sanitized.candles.count, 2, "Expected 2 closed 30m bars")
        XCTAssertEqual(sanitized.report.droppedOpenBars, 1, "Trailing unaligned live quote tick must be stripped so only 1 forming bar is dropped")

        // Verify TradFiOHLCVRouter routes SPY directly to Yahoo without ever calling biquote or emitting a fallback WARN
        let stub = StubPhase1HTTPTransport { _ in
            HTTPResponseData(data: yahooJSON, statusCode: 200, headers: [:], serverDate: Date(timeIntervalSince1970: serverNow), latencyMs: 15)
        }
        let router = TradFiOHLCVRouter(http: stub)
        let logLock = OSAllocatedUnfairLock<[String]>(initialState: [])
        let res = try await router.fetchCandles(asset: spy, timeframe: .m30, preference: .auto) { sev, cat, msg in
            logLock.withLock { $0.append("[\(sev)][\(cat)] \(msg)") }
        }
        XCTAssertEqual(res.providerName, "Yahoo Finance")
        XCTAssertFalse(res.didFallback)
        XCTAssertEqual(stub.requestedURLs.count, 1)
        XCTAssertTrue(stub.requestedURLs[0].contains("yahoo.com"))
        XCTAssertTrue(logLock.withLock { $0 }.isEmpty, "Direct Yahoo routing for SPY must emit zero fallback WARN logs")
    }
}
