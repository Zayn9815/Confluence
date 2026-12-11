import XCTest
import SignalEngine
@testable import Confluence

@MainActor
final class ScalpingDeskAndJournalTests: XCTestCase {
    private func makeIsolatedCoordinator() -> (MarketScannerCoordinator, ConfluenceDataStore, UserDefaults) {
        let suiteName = "com.bilal.confluence.tests.scalp.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettingsStore(defaults: defaults)
        let store = ConfluenceDataStore(inMemory: true)
        let coordinator = MarketScannerCoordinator(settings: settings, store: store)
        return (coordinator, store, defaults)
    }

    func testMain1HHTFBiasSettingsAndPreventionOfInvertedHTF() {
        // 1H bias allowed with 15m and 30m entries
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .m15, configured: .h1), .h1)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .m30, configured: .h1), .h1)
        // Prevent HTF <= Entry
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .h1, configured: .h1), .h4)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .h4, configured: .h1), .d1)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .d1, configured: .h1), .d1)

        let (coordinator, _, _) = makeIsolatedCoordinator()
        coordinator.settings.payload.entryTimeframe = .h1
        coordinator.settings.payload.htfTimeframe = .h4
        // Attempt to pick 1H HTF while on 1H entry must be ignored
        coordinator.handleHTFTimeframeChanged(to: .h1)
        XCTAssertEqual(coordinator.settings.payload.htfTimeframe, .h4)
    }

    func testLegacyPersistedSettingsPayloadDecodesScalpDefaultsSafely() throws {
        let legacyJSON = Data("""
        {
          "htfTimeframe": "4h",
          "entryTimeframe": "15m",
          "minimumConfidencePercent": 75.0
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(PersistedSettingsPayload.self, from: legacyJSON)
        XCTAssertEqual(decoded.entryTimeframe, .m15)
        XCTAssertEqual(decoded.htfTimeframe, .h4)
        XCTAssertEqual(decoded.scalpEntryTimeframe, .m1)
        XCTAssertEqual(decoded.scalpHTFTimeframe, .m15)
        XCTAssertEqual(decoded.scalpScanMode, .singlePair)
        XCTAssertFalse(decoded.scalpSelectedSymbol.isEmpty)
    }

    func testScalpJournalPersistenceIsStrictlyIsolatedFromMainJournalAndCalibration() {
        let (coordinator, store, _) = makeIsolatedCoordinator()
        let now = Date().timeIntervalSince1970

        let scalpTrade = TrackedJournalTrade(
            id: "scalp_btc_1m_1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .m1,
            direction: .long,
            section: .strongSignals,
            status: .winTP1,
            score: 82.0,
            signalBarTimestamp: now - 360,
            entryZoneLow: 59_980,
            entryZoneHigh: 60_020,
            entryPrice: 60_000,
            fillPrice: 60_000,
            stopLoss: 59_820,
            target1: 60_320,
            target2: 60_480,
            isTP2Enabled: true,
            currentPrice: 60_320,
            livePnLPercent: 0.53,
            liveRMultiple: 1.78,
            realizedR: 1.78,
            isWinLocked: true,
            createdAt: now - 300,
            filledAt: now - 240,
            tp1HitAt: now - 120,
            closedAt: now - 120,
            lastEvaluatedAt: now - 120
        )

        let violations = store.upsertScalpJournalEntries([scalpTrade])
        XCTAssertTrue(violations.isEmpty)

        coordinator.journalCoordinator.loadFromStore()
        coordinator.scalpJournalCoordinator.loadFromStore()

        // Strictly isolated: Scalp Journal has 1 winning scalp, Main Journal & Main Calibration have 0
        XCTAssertEqual(coordinator.scalpJournalCoordinator.allEntries.count, 1)
        XCTAssertEqual(coordinator.scalpJournalCoordinator.stat(for: .strongSignals).wins, 1)
        XCTAssertEqual(coordinator.scalpJournalCoordinator.scalpPsychology.currentStreakKind, .win)
        XCTAssertEqual(coordinator.scalpJournalCoordinator.scalpPsychology.currentStreakCount, 1)

        XCTAssertEqual(coordinator.journalCoordinator.allEntries.count, 0)
        XCTAssertEqual(coordinator.headlineCalibrationSummary.resolvedSignals, 0)

        // Clearing Scalp Journal leaves Main untouched
        let mainTrade = TrackedJournalTrade(
            id: "main_eur_1h_1",
            symbol: "EUR/USD",
            assetClass: .forex,
            timeframe: .h1,
            direction: .short,
            section: .strongSignals,
            status: .live,
            score: 79.0,
            signalBarTimestamp: now - 3_600,
            entryZoneLow: 1.0900,
            entryZoneHigh: 1.0910,
            entryPrice: 1.0905,
            fillPrice: 1.0905,
            stopLoss: 1.0940,
            target1: 1.0835,
            target2: 1.0800,
            isTP2Enabled: true,
            currentPrice: 1.0890,
            livePnLPercent: 0.14,
            liveRMultiple: 0.43,
            realizedR: nil,
            isWinLocked: false,
            createdAt: now - 3_500,
            filledAt: now - 3_000,
            lastEvaluatedAt: now - 100
        )
        XCTAssertTrue(store.upsertTrackedJournalEntries([mainTrade]).isEmpty)
        coordinator.journalCoordinator.loadFromStore()
        XCTAssertEqual(coordinator.journalCoordinator.allEntries.count, 1)

        coordinator.scalpJournalCoordinator.clearAllEntries()
        XCTAssertEqual(coordinator.scalpJournalCoordinator.allEntries.count, 0)
        coordinator.journalCoordinator.loadFromStore()
        XCTAssertEqual(coordinator.journalCoordinator.allEntries.count, 1)
    }

    func testScalpHTFTimeframeGuardsPreventHTFLessThanOrEqualEntry() {
        let (coordinator, _, _) = makeIsolatedCoordinator()
        coordinator.handleScalpEntryTimeframeChanged(to: .m5)
        // Selecting 5m entry must bump HTF above 5m (15m or 1H)
        XCTAssertGreaterThan(coordinator.settings.payload.scalpHTFTimeframe.seconds, Timeframe.m5.seconds)

        // Explicitly attempting to set 5m HTF while on 5m entry is ignored
        let before = coordinator.settings.payload.scalpHTFTimeframe
        coordinator.handleScalpHTFTimeframeChanged(to: .m5)
        XCTAssertEqual(coordinator.settings.payload.scalpHTFTimeframe, before)

        // Switching to 1m allows 5m HTF manually
        coordinator.handleScalpEntryTimeframeChanged(to: .m1)
        coordinator.handleScalpHTFTimeframeChanged(to: .m5)
        XCTAssertEqual(coordinator.settings.payload.scalpHTFTimeframe, .m5)
    }

    func testPhase3DualModeScalpJournalReconciliationWarmupAndMainIsolation() throws {
        let (coordinator, _, _) = makeIsolatedCoordinator()
        XCTAssertEqual(coordinator.settings.payload.scalpPayoffMode, .fixedExpiry)

        let barOpen: TimeInterval = 1_781_096_400
        let clock = CandleClockStateMachine.evaluate(
            timeframe: .m1,
            serverNowEpochSeconds: barOpen + 5.0,
            didReceiveBarCloseEvent: true
        )
        let spread = ScalpSpreadEstimate(
            effectiveSpreadBps: 10.0, // 0.10% = $100 on $100,000
            effectiveSpreadPrice: 100.0,
            isSpreadEstimated: false,
            sourceDescription: "OKX Book"
        )
        let veto = ScalpRegimeVetoResult(
            isVetoed: false,
            reasons: [],
            atr10: 120.0,
            atr10Bps: 12.0,
            chop10: 40.0,
            efficiencyRatio10: 0.60,
            dojiCountLast6: 0,
            meanAdjacentOverlapLast6: 0.30,
            medianTrueRange40: 100.0,
            medianBody40Bps: 7.0,
            spread: spread
        )

        // 1. Immediate BUY verdict at 100,000
        let immVerdict = NextCandleScalpVerdict(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .m1,
            payoffMode: .fixedExpiry,
            verdict: .immediateBuy,
            direction: .long,
            confirmationStamp: .confirmed,
            isArmedPreview: false,
            clock: clock,
            targetBarOpenEpochSeconds: barOpen,
            targetBarCloseEpochSeconds: barOpen + 60.0,
            referenceOpenPrice: 100_000.0,
            immediateEntryPrice: 100_000.0,
            marginTargetPrice: nil,
            marginBandLow: nil,
            marginBandHigh: nil,
            invalidationPrice: 99_900.0,
            deltaFromOpenPrice: 0.0,
            convictionScore: 78.0,
            pillarAgreementPercent: 80.0,
            pWick: 0.30,
            hitRate: ScalpHitRateSummary(resolvedCount: 0, wins: 0),
            fixedExpiryBreakevenWinRate: 0.5405,
            spread: spread,
            primaryReason: "High conviction",
            vetoResult: veto,
            trapResult: .clear,
            features: nil,
            wickMargin: nil,
            spotProtectiveLevels: nil,
            antiFlipGuard: nil
        )

        coordinator.scalpJournalCoordinator.recordNextCandleVerdict(immVerdict, nowEpochSeconds: barOpen + 5.0)

        // Expiry bar closes at 100,040 (+$40 > Open -> Pure Close WIN, but < Open + $100 spread -> Spread-Adjusted LOSS!)
        let expiryBar = Candle(
            openTimeEpochSeconds: barOpen,
            closeTimeEpochSeconds: barOpen + 60.0,
            open: 100_000.0,
            high: 100_080.0,
            low: 99_980.0,
            close: 100_040.0,
            volume: 300.0,
            isClosed: true
        )
        let reconciled = coordinator.scalpJournalCoordinator.reconcileNextCandleOutcomes(
            closedCandlesBySymbol: ["BTC/USDT": [expiryBar]],
            timeframe: .m1,
            nowEpochSeconds: barOpen + 65.0
        )
        XCTAssertEqual(reconciled, 1)

        let pureStats = coordinator.scalpJournalCoordinator.dualModeStats(for: .pureClose)
        let spreadStats = coordinator.scalpJournalCoordinator.dualModeStats(for: .spreadAdjusted)

        XCTAssertEqual(pureStats.immediateResolved, 1)
        XCTAssertEqual(pureStats.immediateWins, 1)
        XCTAssertEqual(pureStats.immediateHitRate.displayLabel, "Warmup (1/40)")

        XCTAssertEqual(spreadStats.immediateResolved, 1)
        XCTAssertEqual(spreadStats.immediateWins, 0)
        XCTAssertEqual(spreadStats.immediateHitRate.displayLabel, "Warmup (1/40)")

        // Strict isolation: Main Journal and Main Calibration remain completely untouched
        XCTAssertEqual(coordinator.journalCoordinator.allEntries.count, 0)
        XCTAssertEqual(coordinator.headlineCalibrationSummary.resolvedSignals, 0)
    }
}
