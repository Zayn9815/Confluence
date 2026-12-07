import Foundation
import XCTest
@testable import Confluence
import SignalEngine

final class JournalScheduleStatsTests: XCTestCase {
    // MARK: - Live Quote Freshness & Automatic Journal Tick Tracking Tests

    func testLiveQuoteFreshnessAndAutomaticJournalLiveTickTracking() {
        let now: TimeInterval = 1_776_175_200
        let liveQuote = LivePriceQuote(
            symbol: "BTC/USDT",
            price: 61_000,
            asOfEpochSeconds: now - 3,
            sourceLabel: "Binance Live",
            isStreaming: true
        )
        XCTAssertEqual(liveQuote.freshness(nowEpochSeconds: now), .live)

        // Stale >60s quote -> OFFLINE freshness
        let staleQuote = LivePriceQuote(
            symbol: "BTC/USDT",
            price: 61_000,
            asOfEpochSeconds: now - 90,
            sourceLabel: "Binance Live",
            isStreaming: true
        )
        XCTAssertEqual(staleQuote.freshness(nowEpochSeconds: now), .offline)

        // Entry 60k, SL 59k, Target 1 62k, live 61k -> +1.0R, +1.67%
        let entry = TrackedJournalTrade(
            id: "tj-live-1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .m30,
            direction: .long,
            section: .strongSignals,
            status: .live,
            score: 82.0,
            signalBarTimestamp: now - 2_400,
            entryZoneLow: 59_900,
            entryZoneHigh: 60_100,
            entryPrice: 60_000,
            fillPrice: 60_000,
            stopLoss: 59_000,
            target1: 62_000,
            target2: 63_500,
            isTP2Enabled: true,
            currentPrice: 60_000,
            createdAt: now - 600,
            filledAt: now - 300
        )
        let updated = SignalJournalEngine.evaluateLiveTick(
            entry: entry,
            livePrice: liveQuote.price,
            now: now
        )
        XCTAssertEqual(updated.status, .live)
        XCTAssertEqual(updated.liveRMultiple, 1.0, accuracy: 0.001)
        XCTAssertEqual(updated.livePnLPercent, (1_000.0 / 60_000.0) * 100.0, accuracy: 0.01)
    }

    @MainActor
    func testTP2DefaultOffLegacyRowNotUserEnabledAndDualCalibrationSummaries() {
        let settings = AppSettingsStore()
        XCTAssertFalse(settings.payload.enableTP2Target, "Fresh installs must default enableTP2Target to false")

        let store = ConfluenceDataStore(inMemory: true)
        let base: TimeInterval = 1_776_175_200
        // Simulate an old SwiftData row stored with legacy isTP2Enabled = true and forensics.tp2UserEnabled == nil
        let legacyTrade = TrackedJournalTrade(
            id: "legacy-sd-tp2",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTP1,
            score: 84.0,
            signalBarTimestamp: base - 7_200,
            entryZoneLow: 59_900,
            entryZoneHigh: 60_100,
            entryPrice: 60_000,
            fillPrice: 60_000,
            stopLoss: 59_000,
            target1: 62_000,
            target2: 63_500,
            isTP2Enabled: true,
            currentPrice: 62_100,
            realizedR: 1.925,
            isWinLocked: true,
            createdAt: base - 3_600,
            filledAt: base - 3_600,
            tp1HitAt: base - 1_800,
            closedAt: base - 1_800,
            forensics: JournalForensicsPayload(
                exitTriggerType: "live_tick_tp1",
                hadLiveTickResolution: true,
                tp2UserEnabled: nil
            )
        )
        _ = store.upsertTrackedJournalEntry(legacyTrade)
        let loaded = store.loadTrackedJournalEntries()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertFalse(loaded.first?.isTP2Enabled ?? true, "Legacy SwiftData row without tp2UserEnabled must decode with isTP2Enabled == false")

        let coord = MarketScannerCoordinator(settings: settings, store: store)
        coord.recomputeCalibration()
        XCTAssertEqual(coord.headlineCalibrationSummary.resolvedSignals, 0)
        XCTAssertEqual(coord.closedCandleUnrederivedLiveTickCount, 1)
        XCTAssertEqual(coord.headlineCalibrationInclLiveTicksSummary.resolvedSignals, 1)
        XCTAssertEqual(coord.headlineCalibrationInclLiveTicksSummary.winRate, 1.0, accuracy: 1e-6)
    }

    @MainActor
    func testMultiTimeframeJournalReconciliationResolvesNonActiveTimeframes() async {
        let store = ConfluenceDataStore(inMemory: true)
        let journal = SignalJournalCoordinator(store: store)
        let base: TimeInterval = 1_776_175_200

        // Open H4 trade and open M30 trade while user switched entryTimeframe to H1
        let h4Trade = TrackedJournalTrade(
            id: "mtf-h4-1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h4,
            direction: .long,
            section: .strongSignals,
            status: .live,
            score: 82.0,
            signalBarTimestamp: base,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 100.0,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 104.0,
            isTP2Enabled: false,
            currentPrice: 100.0,
            createdAt: base + 14_400,
            filledAt: base + 14_400,
            lastEvaluatedAt: base + 14_400,
            forensics: JournalForensicsPayload(fillTriggerType: "immediate_zone_fill", tp2UserEnabled: false)
        )
        let m30Trade = TrackedJournalTrade(
            id: "mtf-m30-1",
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .m30,
            direction: .long,
            section: .strongSignals,
            status: .live,
            score: 79.0,
            signalBarTimestamp: base,
            entryZoneLow: 199.5,
            entryZoneHigh: 200.5,
            entryPrice: 200.0,
            fillPrice: 200.0,
            stopLoss: 196.0,
            target1: 208.0,
            target2: 208.0,
            isTP2Enabled: false,
            currentPrice: 200.0,
            createdAt: base + 1_800,
            filledAt: base + 1_800,
            lastEvaluatedAt: base + 1_800,
            forensics: JournalForensicsPayload(fillTriggerType: "immediate_zone_fill", tp2UserEnabled: false)
        )
        _ = store.upsertTrackedJournalEntries([h4Trade, m30Trade])
        journal.loadFromStore()

        let offTFPairs = journal.openTrackedSymbolTimeframes(excluding: .h1)
        XCTAssertEqual(offTFPairs.count, 2)
        XCTAssertTrue(offTFPairs.contains { $0.symbol == "BTC/USDT" && $0.timeframe == .h4 })
        XCTAssertTrue(offTFPairs.contains { $0.symbol == "ETH/USDT" && $0.timeframe == .m30 })

        let h4WinBar = Candle(
            openTimeEpochSeconds: base + 14_400,
            closeTimeEpochSeconds: base + 28_800,
            open: 100.2,
            high: 104.8,
            low: 99.5,
            close: 104.4,
            volume: 500,
            isClosed: true
        )
        let m30LossBar = Candle(
            openTimeEpochSeconds: base + 1_800,
            closeTimeEpochSeconds: base + 3_600,
            open: 200.0,
            high: 201.0,
            low: 195.0,
            close: 195.5,
            volume: 300,
            isClosed: true
        )

        await journal.reconcileClosedCandlesByTimeframe(
            candlesByTimeframeAndSymbol: [
                .h4: ["BTC/USDT": [h4WinBar]],
                .m30: ["ETH/USDT": [m30LossBar]]
            ],
            livePrices: [:],
            livePriceTimestamps: [:],
            now: base + 29_000
        )

        let updatedById = Dictionary(uniqueKeysWithValues: journal.allEntries.map { ($0.id, $0) })
        XCTAssertEqual(updatedById["mtf-h4-1"]?.status, .winTP1)
        XCTAssertEqual(updatedById["mtf-m30-1"]?.status, .loss)
    }

    // MARK: - ScanOnOpenTests

    @MainActor
    func testScanOnOpenRespectsTwoMinuteGapAndScheduleCountdown() {
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        settings.payload.scanOnOpenEnabled = true
        settings.payload.autoScanIntervalMinutes = 30
        let coord = MarketScannerCoordinator(settings: settings, store: store)

        let now: TimeInterval = 1_776_175_200
        // Last scan 60s ago -> MUST NOT trigger scan-on-open (< 2 min gap)
        coord.lastScanDate = Date(timeIntervalSince1970: now - 60)
        XCTAssertFalse(ScanSchedulePolicy.shouldScanOnOpen(
            enabled: coord.settings.payload.scanOnOpenEnabled,
            lastScanEpochSeconds: coord.lastScanDate?.timeIntervalSince1970,
            nowEpochSeconds: now
        ))

        // Last scan 180s ago -> eligible
        coord.lastScanDate = Date(timeIntervalSince1970: now - 180)
        XCTAssertTrue(ScanSchedulePolicy.shouldScanOnOpen(
            enabled: coord.settings.payload.scanOnOpenEnabled,
            lastScanEpochSeconds: coord.lastScanDate?.timeIntervalSince1970,
            nowEpochSeconds: now
        ))

        // Usage estimate reflects configured 30-min default
        let est = coord.scanUsageEstimate
        XCTAssertEqual(est.effectiveIntervalMinutes, 30)
        XCTAssertGreaterThan(est.scansPerDay, 0)
        XCTAssertGreaterThan(est.estimatedRequestsPerDay, 0)
    }

    // MARK: - WinRateBreakdownViewModelTests

    @MainActor
    func testCoordinatorComputesThreeOriginCardsAndTracksWeakAndNewsOutcomes() {
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        // Even with Show Weak / Filtered OFF, weak outcomes still count in Traps & Filtered stats
        settings.payload.showWeakFilteredSignals = false

        let strongOut = SignalOutcomeRecord(
            signalId: "sig-strong-1",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.82,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 2.0,
            strategyIds: ["ict_fvg"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: 1_776_175_000,
            lifecycleStatus: .resolved,
            isLegacyImmediateFill: false,
            origin: .scanner
        )
        let weakOut = SignalOutcomeRecord(
            signalId: "sig-weak-1",
            symbol: "ETH/USDT",
            marketClass: .crypto,
            category: .weakSignal,
            direction: .short,
            predictedProbability: 0.58,
            status: .hitSL,
            netReturnPercent: -1.0,
            rMultiple: -1.0,
            strategyIds: ["ict_fvg"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: 1_776_175_100,
            lifecycleStatus: .resolved,
            isLegacyImmediateFill: false,
            origin: .scanner
        )
        let trapOut = SignalOutcomeRecord(
            signalId: "sig-trap-1",
            symbol: "XAU/USD",
            marketClass: .metals,
            category: .trapAlert,
            direction: .long,
            predictedProbability: 0.74,
            status: .hitTP2,
            netReturnPercent: 2.5,
            rMultiple: 2.5,
            strategyIds: ["trap_bull_bear_sweep"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: 1_776_175_200,
            lifecycleStatus: .resolved,
            isLegacyImmediateFill: false,
            origin: .scanner
        )
        store.updateOutcome(strongOut)
        store.updateOutcome(weakOut)
        store.updateOutcome(trapOut)

        let coord = MarketScannerCoordinator(settings: settings, store: store)
        XCTAssertEqual(coord.originWinRates.count, 3)

        let strongCard = coord.originWinRates.first { $0.group == .strongSignals }
        let weakCard = coord.originWinRates.first { $0.group == .weakAndFiltered }
        let trapCard = coord.originWinRates.first { $0.group == .trapAlerts }

        XCTAssertEqual(strongCard?.wins, 1)
        XCTAssertEqual(strongCard?.losses, 0)
        XCTAssertEqual(weakCard?.losses, 1) // weakOut tracked even with Show Weak OFF
        XCTAssertEqual(trapCard?.wins, 1)

        // 3 automatic Journal sections always populated
        XCTAssertEqual(coord.journalSectionStats.map(\.section), [.strongSignals, .weakAndFiltered, .trapAlerts])

        // Bucket 60-69 is empty -> "No trades yet"
        let bucket60 = coord.strengthBuckets.first { $0.id == "60_69" }
        XCTAssertEqual(bucket60?.summaryText, "No trades yet")
    }
}
