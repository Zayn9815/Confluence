import Foundation
import SwiftData
import SwiftUI
import XCTest
@testable import Confluence
import SignalEngine

final class V15M2ServicesTests: XCTestCase {
    // MARK: - YahooPricingProtobufDecoder Tests

    private func encodeVarint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        while v >= 0x80 {
            out.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        out.append(UInt8(v))
        return out
    }

    private func encodeZigZag(_ value: Int64) -> UInt64 {
        UInt64(bitPattern: (value << 1) ^ (value >> 63))
    }

    private func encodeFloat32(_ value: Float) -> [UInt8] {
        let bits = value.bitPattern
        return [
            UInt8(bits & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 24) & 0xFF)
        ]
    }

    func testYahooProtobufDecoderAndScaleGuards() {
        // Construct a real Yahoo PricingData protobuf wire frame:
        // field 1 (id: string), field 2 (price: float), field 3 (time: sint64 ms),
        // field 8 (changePercent: float), field 12 (marketHours: varint)
        var bytes: [UInt8] = []
        let symBytes = Array("EURUSD=X".utf8)
        bytes += encodeVarint((1 << 3) | 2)
        bytes += encodeVarint(UInt64(symBytes.count))
        bytes += symBytes

        bytes += encodeVarint((2 << 3) | 5)
        bytes += encodeFloat32(1.08425)

        let tsMs: Int64 = 1_760_050_000_000
        bytes += encodeVarint((3 << 3) | 0)
        bytes += encodeVarint(encodeZigZag(tsMs))

        bytes += encodeVarint((8 << 3) | 5)
        bytes += encodeFloat32(0.42)

        bytes += encodeVarint((12 << 3) | 0)
        bytes += encodeVarint(1)

        let b64 = Data(bytes).base64EncodedString()
        let decoded = YahooPricingProtobufDecoder.decodeBase64(b64)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.id, "EURUSD=X")
        XCTAssertEqual(decoded?.price ?? 0, 1.08425, accuracy: 0.0001)
        XCTAssertEqual(decoded?.timestampEpochSeconds ?? 0, 1_760_050_000, accuracy: 0.5)
        XCTAssertEqual(decoded?.changePercent ?? 0, 0.42, accuracy: 0.01)
        XCTAssertEqual(decoded?.marketHours, 1)

        // Bad-tick & scale guards:
        // FX >2% rejected, <=2% accepted
        XCTAssertTrue(YahooPricingProtobufDecoder.isAcceptableTick(marketClass: .forex, price: 1.09, referenceClose: 1.08))
        XCTAssertFalse(YahooPricingProtobufDecoder.isAcceptableTick(marketClass: .forex, price: 1.15, referenceClose: 1.08))
        // SPY (~550) vs US500 (~5500) scale mismatch rejected
        XCTAssertFalse(YahooPricingProtobufDecoder.isAcceptableTick(marketClass: .indices, price: 550.0, referenceClose: 5_500.0))
        // GC=F diverging >2% from spot XAU/USD rejected (triggers biquote fallback)
        XCTAssertFalse(YahooPricingProtobufDecoder.isAcceptableTick(marketClass: .metals, price: 2_690.0, referenceClose: 2_600.0))
        // Stocks allow up to 5%
        XCTAssertTrue(YahooPricingProtobufDecoder.isAcceptableTick(marketClass: .stocks, price: 208.0, referenceClose: 200.0))
        XCTAssertFalse(YahooPricingProtobufDecoder.isAcceptableTick(marketClass: .stocks, price: 220.0, referenceClose: 200.0))
    }

    func testBinanceKlineStreamParser() {
        let frame = #"{"stream":"btcusdt@kline_1m","data":{"e":"kline","E":1760050005000,"s":"BTCUSDT","k":{"s":"BTCUSDT","c":"61234.50","v":"12.34","x":false}}}"#
        let parsed = BinanceLiveStreamParser.parseKlineFrame(frame)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.binanceSymbol, "BTCUSDT")
        XCTAssertEqual(parsed?.price ?? 0, 61_234.50, accuracy: 0.01)
        XCTAssertEqual(parsed?.isCandleClosed, false)
    }

    // MARK: - LivePriceEngine 8-Symbol LRU Cap & Release Tests

    func testLivePriceEngineEightSymbolCapAndRelease() async {
        let engine = LivePriceEngine(onQuote: { _ in })
        await engine.updateModes(tradFi: .off, crypto: .off)

        let batch1 = ["BTC/USDT", "ETH/USDT", "SOL/USDT", "EUR/USD", "GBP/USD", "USD/JPY"]
        let active1 = await engine.acquire(owner: "owner_a", symbols: batch1)
        XCTAssertEqual(active1.count, 6)

        // Adding 4 more symbols via a newer owner must cap total at 8 (LRU drops oldest symbols)
        let batch2 = ["XAU/USD", "US500", "NAS100", "AAPL"]
        let active2 = await engine.acquire(owner: "owner_b", symbols: batch2)
        XCTAssertEqual(active2.count, 8)
        XCTAssertTrue(active2.contains("AAPL"))
        XCTAssertTrue(active2.contains("XAU/USD"))

        // Releasing owner_b restores owner_a's 6 symbols; releasing owner_a empties list
        let active3 = await engine.release(owner: "owner_b")
        XCTAssertEqual(active3.count, 6)
        let active4 = await engine.release(owner: "owner_a")
        XCTAssertTrue(active4.isEmpty)
    }

    @MainActor
    func testLivePriceServicePerSymbolSlotsLRUEvictionAndTimestampSanitizer() async {
        // 1. Upstream timestamp sanitizer preserves genuine stale timestamps while clamping bad/future clocks
        let now: TimeInterval = 1_760_200_000
        let fridayClose = now - 172_800 // 48h old
        XCTAssertEqual(LivePriceEngine.sanitizeUpstreamTimestamp(fridayClose, now: now), fridayClose, accuracy: 0.001)
        XCTAssertEqual(LivePriceEngine.sanitizeUpstreamTimestamp(now + 600, now: now), now, accuracy: 0.001)
        XCTAssertEqual(LivePriceEngine.sanitizeUpstreamTimestamp(100, now: now), now, accuracy: 0.001)
        XCTAssertEqual(LivePriceEngine.sanitizeUpstreamTimestamp(nil, now: now), now, accuracy: 0.001)

        // 2. Per-symbol LiveQuoteSlot isolation + 8-symbol LRU eviction honesty
        struct OfflineStubTransport: HTTPTransport {
            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                throw URLError(.notConnectedToInternet)
            }
            func estimatedClockSkewSeconds() async -> TimeInterval { 0.0 }
        }
        let service = LivePriceService(http: OfflineStubTransport())
        service.setForegroundActive(true)
        service.updateModes(tradFi: .poll10s, crypto: .poll3s)

        let btcSlot = service.slot(for: "BTC/USDT")
        let eurSlot = service.slot(for: "EUR/USD")
        XCTAssertTrue(btcSlot === service.slot(for: "BTC/USDT"), "slot(for:) must return stable per-symbol instance")

        service.acquire(owner: "owner_a", symbols: ["BTC/USDT", "ETH/USDT", "SOL/USDT", "EUR/USD", "GBP/USD", "USD/JPY"])
        service.acquire(owner: "owner_b", symbols: ["XAU/USD", "US500", "NAS100", "AAPL"])
        await service.flushPendingCommands()

        XCTAssertEqual(service.activeSymbols.count, 8)
        XCTAssertTrue(service.isSymbolTracked("AAPL"))
        XCTAssertTrue(service.isSymbolTracked("XAU/USD"))
        // Oldest tail symbols beyond the 8-symbol LRU cap MUST honestly report untracked
        XCTAssertFalse(service.isSymbolTracked("GBP/USD"))
        XCTAssertFalse(service.isSymbolTracked("USD/JPY"))

        // Ingesting a quote on BTC updates ONLY BTC's slot, leaving EUR's slot nil
        let btcQuote = LivePriceQuote(
            symbol: "BTC/USDT",
            price: 68_500.0,
            asOfEpochSeconds: now,
            sourceLabel: "Test",
            isStreaming: true
        )
        service.ingestExternalQuote(btcQuote)
        XCTAssertEqual(btcSlot.quote?.price, 68_500.0)
        XCTAssertNil(eurSlot.quote)

        // Backgrounding immediately marks all symbols untracked
        service.setForegroundActive(false)
        XCTAssertFalse(service.isSymbolTracked("AAPL"))
        XCTAssertFalse(service.isSymbolTracked("XAU/USD"))

        // Clean up active owners
        service.release(owner: "owner_b")
        service.release(owner: "owner_a")
        await service.flushPendingCommands()
    }

    @MainActor
    func testSignalJournalCoordinatorPerEntrySlotAndNarrativePreservationOnDemotion() {
        let store = ConfluenceDataStore(inMemory: true)
        let coordinator = SignalJournalCoordinator(store: store)

        let slotA = coordinator.liveTickSlot(for: "entry-a")
        XCTAssertTrue(slotA === coordinator.liveTickSlot(for: "entry-a"))
        XCTAssertNil(slotA.metrics)

        let base: TimeInterval = 1_760_000_000
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Structure",
            whatHappened: "Conflict test",
            beginnerPsychology: "B",
            proPsychology: "P",
            behavioralBadges: [],
            evidence: []
        )
        let narrative = SignalNarrative(
            title: "Why Consider This Trade",
            summary: "Institutional sweep with displacement.",
            actionHint: "Wait for pullback."
        )
        let longSig = TradeSignal(
            id: "sig-long",
            fingerprint: "fp-long",
            symbol: "EUR/USD",
            displayName: "EUR/USD",
            marketClass: .forex,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 78.0,
            regime: .trending,
            riskState: .safe,
            killzone: .london,
            htfBias: .long,
            generatedAtEpochSeconds: base,
            barCloseEpochSeconds: base,
            levels: nil,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "Test",
            narrative: narrative
        )
        let shortSig = TradeSignal(
            id: "sig-short",
            fingerprint: "fp-short",
            symbol: "EUR/USD",
            displayName: "EUR/USD",
            marketClass: .forex,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .short,
            tier: .highConviction,
            confidencePercent: 74.0,
            regime: .trending,
            riskState: .safe,
            killzone: .london,
            htfBias: .short,
            generatedAtEpochSeconds: base,
            barCloseEpochSeconds: base,
            levels: nil,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "Test",
            narrative: narrative
        )

        let resolved = coordinator.resolveDirectionConflicts([longSig, shortSig])
        XCTAssertEqual(resolved.count, 2)
        XCTAssertTrue(resolved.allSatisfy { $0.category == .weakSignal })
        XCTAssertTrue(resolved.allSatisfy { $0.narrative == narrative }, "Demoting opposing signals must preserve narrative")
    }

    // MARK: - On-Disk SwiftData v1.5 -> v1.6 Additive Migration Test (12 -> 13 tables)

    @MainActor
    func testSwiftDataV15ToV16AdditiveMigrationPreservesLegacyTablesAndPersistsTrackedJournal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_v16_mig_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("confluence_v16.store")

        // 1. Seed a 12-table v1.5 on-disk store (including legacy Demo tables, without TrackedSignalJournalEntry)
        do {
            let v15Schema = Schema([
                PersistedSignalRecord.self,
                StoredNotificationItem.self,
                DiagnosticLogEntry.self,
                TrapLogEntry.self,
                TradeLedgerEntry.self,
                TradeReplayCandleCache.self,
                PersistedOutcomeRecord.self,
                CrashLogEntry.self,
                JournalEntry.self,
                DemoWalletRecord.self,
                DemoPositionRecord.self,
                DemoWalletTransactionRecord.self
            ])
            let v15Config = ModelConfiguration(schema: v15Schema, url: storeURL)
            let v15Container = try ModelContainer(for: v15Schema, configurations: [v15Config])
            let ctx = ModelContext(v15Container)
            ctx.insert(JournalEntry(
                id: "j-v15-keep",
                symbol: "EUR/USD",
                marketRaw: MarketClass.forex.rawValue,
                timeframeRaw: Timeframe.h1.rawValue,
                directionRaw: TradeDirection.long.rawValue,
                plannedEntry: 1.10,
                stopLoss: 1.095,
                tp1: 1.11
            ))
            ctx.insert(DemoWalletRecord(id: "primary", cashBalanceUSD: 1_250))
            try ctx.save()
        }

        // 2. Reopen with 13-table ConfluenceDataStore -> zero quarantine, existing rows preserved
        let store = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL)
        XCTAssertFalse(store.didQuarantineCorruptStore)
        XCTAssertEqual(store.fetchJournalEntries().first?.id, "j-v15-keep")

        // 3. Persist TrackedJournalTrade and verify round-trip across disk reopen
        let now: TimeInterval = 1_776_175_200
        let tracked = TrackedJournalTrade(
            id: "tj-disk-1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .m30,
            direction: .long,
            section: .strongSignals,
            status: .live,
            score: 84.0,
            signalBarTimestamp: now,
            entryZoneLow: 59_900,
            entryZoneHigh: 60_100,
            entryPrice: 60_000,
            fillPrice: 60_000,
            stopLoss: 59_000,
            target1: 62_000,
            target2: 63_500,
            isTP2Enabled: true,
            currentPrice: 60_500,
            livePnLPercent: 0.83,
            liveRMultiple: 0.50,
            createdAt: now,
            filledAt: now
        )
        store.upsertTrackedJournalEntry(tracked)

        let reopened = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL)
        XCTAssertFalse(reopened.didQuarantineCorruptStore)
        let loaded = reopened.loadTrackedJournalEntries()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, "tj-disk-1")
        XCTAssertEqual(loaded.first?.timeframe, .m30)
        XCTAssertEqual(loaded.first?.section, .strongSignals)
    }

    // MARK: - Backup v2 Round-Trip + Legacy Archive Import + SecretRedactor Tests

    @MainActor
    func testBackupV2RoundTripLegacyV1ImportAndSecretRedactor() throws {
        // 1. SecretRedactor strips sk- and sk-or- keys cleanly
        let rawText = "deepseek=sk-1234567890abcdefghij openrouter=sk-or-v1-abcdef0123456789abcdef"
        let scrubbed = SecretRedactor.redact(rawText)
        XCTAssertFalse(scrubbed.contains("sk-1234567890"))
        XCTAssertFalse(scrubbed.contains("sk-or-v1-abcdef"))
        XCTAssertTrue(scrubbed.contains("[REDACTED_API_KEY]"))
        XCTAssertTrue(scrubbed.contains("[REDACTED_OPENROUTER_KEY]"))

        // 2. Backup v2 round-trip includes TrackedJournalTrade entries & CSV export
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        let now: TimeInterval = 1_776_175_200
        let sampleTracked = TrackedJournalTrade(
            id: "tj-backup-1",
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .m30,
            direction: .short,
            section: .weakAndFiltered,
            status: .winTP1,
            score: 62.0,
            signalBarTimestamp: now,
            entryZoneLow: 3_000,
            entryZoneHigh: 3_010,
            entryPrice: 3_005,
            fillPrice: 3_005,
            stopLoss: 3_065,
            target1: 2_885,
            target2: 2_825,
            isTP2Enabled: true,
            currentPrice: 2_885,
            livePnLPercent: 3.99,
            liveRMultiple: 2.0,
            realizedR: 2.0,
            isWinLocked: true,
            createdAt: now,
            filledAt: now,
            tp1HitAt: now + 1_800,
            closedAt: now + 3_600,
            filterReason: "Score 62 < 70"
        )
        store.upsertTrackedJournalEntry(sampleTracked)

        let archive = BackupArchiveService.buildArchive(settings: settings.payload, store: store, appVersion: "1.5.0")
        XCTAssertEqual(archive.schemaVersion, 2)
        XCTAssertEqual(archive.trackedJournalEntries.count, 1)
        let encoded = try BackupArchiveService.encodeRedactedArchiveData(archive)

        let targetStore = ConfluenceDataStore(inMemory: true)
        let targetSettings = AppSettingsStore()
        let summary = try BackupArchiveService.restoreArchive(
            from: encoded,
            mode: .replace,
            settingsStore: targetSettings,
            dataStore: targetStore
        )
        XCTAssertEqual(summary.schemaVersion, 2)
        XCTAssertEqual(targetStore.loadTrackedJournalEntries().first?.id, "tj-backup-1")

        let csv = BackupArchiveService.buildTrackedJournalCSV(entries: [sampleTracked])
        XCTAssertTrue(csv.contains("ETH/USDT"))
        XCTAssertTrue(csv.contains("weak_and_filtered"))
        XCTAssertTrue(csv.contains("win_tp1"))

        // 3. Legacy v1/v2 archive (omitting trackedJournalEntries, even with obsolete demoWallet key) decodes cleanly
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "exportedAtISO8601": "2026-04-01T00:00:00Z",
          "appBundleId": "com.bilal.confluence",
          "appVersion": "1.4.0",
          "settings": {},
          "signals": [],
          "outcomes": [],
          "tradeLedger": [],
          "journalEntries": [],
          "demoWallet": { "cashBalanceUSD": 1000 }
        }
        """
        let decodedLegacy = try BackupArchiveService.decodeAndValidateArchive(from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.schemaVersion, 1)
        XCTAssertTrue(decodedLegacy.trackedJournalEntries.isEmpty)
    }

    // MARK: - Phase 3: SecretRedactor x-api-key, Earliest Pre-News, Forensics Votes & Targeted Journal Prune

    @MainActor
    func testPhase3SecretRedactorEarliestPreNewsForensicsConfirmVotesAndDataStorePrune() {
        // 1. SecretRedactor scrubs x-api-key in both HTTP header and JSON forms
        let leakyHeader = "x-api-key: SECRET_HEADER_TOKEN_12345"
        let leakyJSON = #"{"x-api-key":"SECRET_JSON_TOKEN_67890"}"#
        let cleanHeader = SecretRedactor.redact(leakyHeader)
        let cleanJSON = SecretRedactor.redact(leakyJSON)
        XCTAssertFalse(cleanHeader.contains("SECRET_HEADER_TOKEN_12345"))
        XCTAssertTrue(cleanHeader.contains("[REDACTED]"))
        XCTAssertFalse(cleanJSON.contains("SECRET_JSON_TOKEN_67890"))
        XCTAssertTrue(cleanJSON.contains("[REDACTED]"))

        // 2. imminentPreNewsEvent returns the EARLIEST event across ALL active watchlist assets
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        let coordinator = MarketScannerCoordinator(settings: settings, store: store)
        let now = Date().timeIntervalSince1970
        let usdLater = EconomicEvent(
            semanticKey: "US|cpi|later",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: now + 45 * 60,
            actual: nil,
            forecast: 2.8,
            supportsActualRelease: true
        )
        let eurEarlier = EconomicEvent(
            semanticKey: "EU|ecb|earlier",
            source: .biquote,
            countryCode: "EU",
            currency: "EUR",
            name: "ECB Rate Decision",
            canonicalIndicator: .centralBankRate,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: now + 8 * 60,
            actual: nil,
            forecast: 3.0,
            supportsActualRelease: true
        )
        coordinator.calendarEvents = [usdLater, eurEarlier]
        let imminent = coordinator.imminentPreNewsEvent
        XCTAssertEqual(imminent?.event.semanticKey, "EU|ecb|earlier", "Must select earliest event across all active assets")
        XCTAssertEqual(imminent?.isBlackoutActive, true)

        // 3. Targeted journal upsert (<=25 batch) + predicate/fetchOffset prune preserves open rows
        let base: TimeInterval = 1_760_000_000
        let votePayload = JournalForensicsPayload(
            strategyVotes: [
                StrategyVote(
                    strategyID: StrategyID.ictBos.rawValue,
                    pillar: StrategyPillar.structureICT.rawValue,
                    vote: "confirm",
                    weight: 1.2,
                    detail: "Clean bullish BOS displacement"
                )
            ]
        )
        func makeTrade(id: String, status: JournalTradeStatus, offset: TimeInterval, forensics: JournalForensicsPayload? = nil) -> TrackedJournalTrade {
            let created = base + offset
            let closed: TimeInterval? = status.isClosed ? (created + 3_600) : nil
            return TrackedJournalTrade(
                id: id,
                symbol: "BTC/USDT",
                assetClass: .crypto,
                timeframe: .h1,
                direction: .long,
                section: .strongSignals,
                status: status,
                score: 80.0,
                signalBarTimestamp: created - 3_600,
                entryZoneLow: 59_900,
                entryZoneHigh: 60_100,
                entryPrice: 60_000,
                fillPrice: status == .pending ? nil : 60_000,
                stopLoss: 59_000,
                target1: 62_000,
                target2: 63_500,
                isTP2Enabled: true,
                currentPrice: 60_500,
                livePnLPercent: 0.8,
                liveRMultiple: 0.5,
                realizedR: status == .winTP1 ? 1.5 : (status == .loss ? -1.0 : nil),
                isWinLocked: status == .winTP1 || status == .winTrackingTP2,
                createdAt: created,
                filledAt: status == .pending ? nil : created,
                tp1HitAt: (status == .winTP1 || status == .winTrackingTP2) ? (created + 1_800) : nil,
                closedAt: closed,
                forensics: forensics
            )
        }

        let openLive = makeTrade(id: "open-live", status: .live, offset: 100, forensics: votePayload)
        let closed1 = makeTrade(id: "closed-1", status: .winTP1, offset: 200)
        let closed2 = makeTrade(id: "closed-2", status: .loss, offset: 300)
        let closed3 = makeTrade(id: "closed-3", status: .winTP1, offset: 400)
        let closed4 = makeTrade(id: "closed-4", status: .loss, offset: 500)

        let violations = store.upsertTrackedJournalEntries([openLive, closed1, closed2, closed3, closed4])
        XCTAssertTrue(violations.isEmpty)

        // Update an existing row via small-batch predicate lookup (must not duplicate)
        let updatedOpen = makeTrade(id: "open-live", status: .winTrackingTP2, offset: 100, forensics: votePayload)
        _ = store.upsertTrackedJournalEntries([updatedOpen])

        // Prune closed entries keeping only 2 newest -> open-live MUST survive, closed-1 & closed-2 deleted
        store.pruneClosedJournalEntries(keepingNewest: 2)
        let remaining = store.loadTrackedJournalEntries()
        let remainingIDs = Set(remaining.map(\.id))
        XCTAssertEqual(remaining.count, 3)
        XCTAssertTrue(remainingIDs.contains("open-live"))
        XCTAssertTrue(remainingIDs.contains("closed-3"))
        XCTAssertTrue(remainingIDs.contains("closed-4"))
        XCTAssertEqual(remaining.first { $0.id == "open-live" }?.status, .winTrackingTP2)

        // 4. TradeForensicsExporter picks up StrategyVote with vote == "confirm"
        coordinator.journalCoordinator.loadFromStore()
        let records = TradeForensicsExporter.buildTradeRecords(window: .all, coordinator: coordinator)
        let openRecord = records.first { $0.id == "open-live" }
        XCTAssertNotNil(openRecord)
        XCTAssertTrue(
            openRecord?.conceptsTriggered.contains(where: { $0.contains("Clean bullish BOS displacement") }) ?? false,
            "TradeForensicsExporter must include confirm strategy votes"
        )
    }

    func testPhase4SignalGivenTimeAndValidityCountdownFormatting() {
        // 2026-06-10 14:10:00 UTC
        let barClose: TimeInterval = 1_781_100_600
        let twelveMinsLater = barClose + 720
        let sameDayText = TimeDisplayFormatter.formatSignalGivenTime(
            barCloseEpochSeconds: barClose,
            nowEpochSeconds: twelveMinsLater,
            use24Hour: false,
            useUTC: true
        )
        XCTAssertEqual(sameDayText, "Given 2:10 PM UTC (12m ago)")

        let sameDay24 = TimeDisplayFormatter.formatSignalGivenTime(
            barCloseEpochSeconds: barClose,
            nowEpochSeconds: barClose + 30,
            use24Hour: true,
            useUTC: true
        )
        XCTAssertEqual(sameDay24, "Given 14:10 UTC (just now)")

        // Prior day signal must include date + relative age
        let nextDayNow = barClose + 18 * 3_600
        let priorDayText = TimeDisplayFormatter.formatSignalGivenTime(
            barCloseEpochSeconds: barClose,
            nowEpochSeconds: nextDayNow,
            use24Hour: true,
            useUTC: true
        )
        XCTAssertTrue(priorDayText.hasPrefix("Given Jun 10, 14:10 UTC (18h ago)"), "Got: \(priorDayText)")

        // Validity countdown formatting (active vs expired)
        XCTAssertEqual(TimeDisplayFormatter.formatValidityCountdown(remainingSeconds: 1_080), "18m left")
        XCTAssertEqual(TimeDisplayFormatter.formatValidityCountdown(remainingSeconds: 45), "45s left")
        XCTAssertEqual(TimeDisplayFormatter.formatValidityCountdown(remainingSeconds: -30), "Expired")
        XCTAssertEqual(TimeDisplayFormatter.formatValidityCountdown(remainingSeconds: -360), "Expired 6m ago")
        XCTAssertEqual(TimeDisplayFormatter.formatValidityCountdown(remainingSeconds: .nan), "Expired")
    }

    func testPhase5FeedOrganizerValiditySortingGroupingMacroTickerAndDeepLinks() {
        // 2026-06-10 14:10:00 UTC (Wednesday — FX & Crypto both open)
        let now: TimeInterval = 1_781_100_600
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Price-Action Proxies",
            whatHappened: "Sweep and displacement.",
            beginnerPsychology: "Chasing breakouts.",
            proPsychology: "Absorbed liquidity.",
            behavioralBadges: ["Sweep"],
            evidence: []
        )
        let levels = TradeLevels(
            entryLow: 99.90,
            entryHigh: 100.10,
            entryMid: 100.00,
            stopLoss: 99.00,
            tp1: 102.00,
            tp2: 103.50,
            riskPercent: 1.0,
            reward1Percent: 2.0,
            reward2Percent: 3.5,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5
        )

        func makeSig(
            fp: String,
            symbol: String,
            marketClass: MarketClass,
            timeframe: Timeframe,
            category: SignalCategory = .strongSignal,
            score: Double,
            barClose: TimeInterval,
            preNews: String? = nil,
            postNews: String? = nil
        ) -> TradeSignal {
            TradeSignal(
                id: fp,
                fingerprint: fp,
                symbol: symbol,
                displayName: symbol,
                marketClass: marketClass,
                timeframe: timeframe,
                htfTimeframe: .h4,
                category: category,
                direction: .long,
                tier: .highConviction,
                confidencePercent: score,
                regime: .trending,
                riskState: .safe,
                killzone: .newYork,
                htfBias: .long,
                generatedAtEpochSeconds: barClose + 60,
                barCloseEpochSeconds: barClose,
                levels: levels,
                alignedStrategies: [],
                rejectionReasons: [],
                psychologyReport: psych,
                preNewsBadge: preNews,
                postNewsCatalystBadge: postNews,
                dataProvider: "TestFeed"
            )
        }

        // Valid EUR/USD 1H (fresh barClose, quote right at entry)
        let eur1H = makeSig(
            fp: "fp-eur-1h",
            symbol: "EUR/USD",
            marketClass: .forex,
            timeframe: .h1,
            score: 76.0,
            barClose: now - 600,
            preNews: "USD CPI in 40m",
            postNews: "USD NFP Surprise +2.1σ"
        )
        // Valid EUR/USD 15m (second timeframe for same pair, duplicate macro badges)
        let eur15m = makeSig(
            fp: "fp-eur-15m",
            symbol: "EUR/USD",
            marketClass: .forex,
            timeframe: .m15,
            score: 72.0,
            barClose: now - 300,
            preNews: "USD CPI in 40m",
            postNews: "USD NFP Surprise +2.1σ"
        )
        // Invalid BTC/USDT 1H (higher score 92, but expired > 3h window)
        let btcExpired = makeSig(
            fp: "fp-btc-exp",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            score: 92.0,
            barClose: now - 15_000,
            preNews: "USD CPI in 40m"
        )
        // Weak signal for deep-link check
        let weakSig = makeSig(
            fp: "fp-weak-1",
            symbol: "ETH/USDT",
            marketClass: .crypto,
            timeframe: .m30,
            category: .weakSignal,
            score: 58.0,
            barClose: now - 600
        )

        let quotes: [String: LivePriceQuote] = [
            "EUR/USD": LivePriceQuote(symbol: "EUR/USD", price: 100.00, asOfEpochSeconds: now - 5, sourceLabel: "Test", isStreaming: true),
            "BTC/USDT": LivePriceQuote(symbol: "BTC/USDT", price: 100.00, asOfEpochSeconds: now - 5, sourceLabel: "Test", isStreaming: true)
        ]
        let tracked: Set<String> = ["EUR/USD", "BTC/USDT"]

        // 1. Default (activeOnly: false, groupByPair: false): valid signals on top, invalid sunk below even with higher score
        let flatAll = SignalFeedOrganizer.organize(
            signals: [btcExpired, eur15m, eur1H],
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: false,
            groupByPair: false,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now
        )
        XCTAssertEqual(flatAll.entries.map(\.id), ["fp-eur-1h", "fp-eur-15m", "fp-btc-exp"])
        XCTAssertEqual(flatAll.hiddenInvalidCount, 0)
        XCTAssertEqual(flatAll.activeCount, 2)
        XCTAssertEqual(flatAll.invalidCount, 1)

        // 2. Active Only ON hides Invalid · Do Not Trade and reports hiddenInvalidCount
        let activeOnlyRes = SignalFeedOrganizer.organize(
            signals: [btcExpired, eur15m, eur1H],
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: true,
            groupByPair: false,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now
        )
        XCTAssertEqual(activeOnlyRes.entries.map(\.id), ["fp-eur-1h", "fp-eur-15m"])
        XCTAssertEqual(activeOnlyRes.hiddenInvalidCount, 1)

        // 3. Group by Pair collapses EUR/USD 15m + 1H into one card and honors selected timeframe
        let groupedDefault = SignalFeedOrganizer.organize(
            signals: [btcExpired, eur15m, eur1H],
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: false,
            groupByPair: true,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now
        )
        XCTAssertEqual(groupedDefault.entries.count, 2)
        XCTAssertEqual(groupedDefault.entries[0].primarySignal.fingerprint, "fp-eur-1h")
        XCTAssertEqual(groupedDefault.entries[0].groupedSignals.map(\.timeframe), [.m15, .h1])
        XCTAssertEqual(groupedDefault.entries[1].primarySignal.fingerprint, "fp-btc-exp")

        let groupedSelect15m = SignalFeedOrganizer.organize(
            signals: [btcExpired, eur15m, eur1H],
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: false,
            groupByPair: true,
            selectedTimeframeBySymbol: ["EUR/USD": .m15],
            nowEpochSeconds: now
        )
        XCTAssertEqual(groupedSelect15m.entries[0].primarySignal.fingerprint, "fp-eur-15m")

        // 4. Collapsible Macro Ticker deduplicates repeating banners across cards
        let macroItems = SignalFeedOrganizer.buildMacroCatalystItems(
            signals: [eur1H, eur15m, btcExpired],
            imminentPreNews: nil,
            calendarEvents: [],
            nowEpochSeconds: now
        )
        XCTAssertEqual(macroItems.count, 2)
        XCTAssertEqual(macroItems[0].text, "USD CPI in 40m")
        XCTAssertEqual(macroItems[1].text, "USD NFP Surprise +2.1σ")

        // 5. Deep-link resolver handles weak signals, disables activeOnly, and selects grouped timeframe
        let linkGrouped = SignalFeedOrganizer.resolveDeepLink(
            fingerprint: "fp-eur-15m",
            category: .strongSignal,
            allSignals: [eur1H, eur15m, btcExpired, weakSig],
            currentActiveOnly: true
        )
        XCTAssertEqual(linkGrouped.feedFilter, .strong)
        XCTAssertTrue(linkGrouped.shouldDisableActiveOnly)
        XCTAssertEqual(linkGrouped.selectedSymbol, "EUR/USD")
        XCTAssertEqual(linkGrouped.selectedTimeframe, .m15)

        let linkWeak = SignalFeedOrganizer.resolveDeepLink(
            fingerprint: "fp-weak-1",
            category: nil,
            allSignals: [eur1H, eur15m, btcExpired, weakSig],
            currentActiveOnly: false
        )
        XCTAssertEqual(linkWeak.feedFilter, .weak)
        XCTAssertFalse(linkWeak.shouldDisableActiveOnly)
        XCTAssertEqual(linkWeak.selectedSymbol, "ETH/USDT")
        XCTAssertEqual(linkWeak.selectedTimeframe, .m30)
    }

    @MainActor
    func testPhase6ThemeWCAGAMOLEDAndWebViewMemoryWarningSafety() {
        let dark = ConfluencePalette.resolve(
            colorScheme: .dark,
            usePureBlackAMOLED: true,
            useColorBlindSafe: false,
            themePreset: .champagneObsidian
        )
        XCTAssertTrue(dark.isPureBlackAMOLED)
        XCTAssertEqual(dark.chart.background.hexString, "#000000")
        XCTAssertEqual(dark.onDestructiveInk, Color(hex: 0x06080D))

        let darkCB = ConfluencePalette.resolve(
            colorScheme: .dark,
            usePureBlackAMOLED: false,
            useColorBlindSafe: true,
            themePreset: .champagneObsidian
        )
        XCTAssertEqual(darkCB.onDestructiveInk, Color(hex: 0x06080D))

        let light = ConfluencePalette.resolve(
            colorScheme: .light,
            usePureBlackAMOLED: false,
            useColorBlindSafe: true,
            themePreset: .opalLiquidGlass
        )
        XCTAssertEqual(light.onDestructiveInk, .white)
        XCTAssertEqual(light.chart.background.hexString, "#F4F7FC")

        // Verify memory-warning teardown on TradingViewWebSessionManager is safe when unallocated
        TradingViewWebSessionManager.shared.handleMemoryWarning()
        XCTAssertFalse(TradingViewWebSessionManager.shared.hasRetainedWebView)
    }

    func testSignalFeedOrganizerLatestSortOrderAndPairSearch() {
        let now: TimeInterval = 1_760_000_000
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Price-Action Proxies",
            whatHappened: "Sweep and displacement.",
            beginnerPsychology: "Chasing breakouts.",
            proPsychology: "Absorbed liquidity.",
            behavioralBadges: ["Sweep"],
            evidence: []
        )
        let levels = TradeLevels(
            entryLow: 99.90,
            entryHigh: 100.10,
            entryMid: 100.00,
            stopLoss: 99.00,
            tp1: 102.00,
            tp2: 103.50,
            riskPercent: 1.0,
            reward1Percent: 2.0,
            reward2Percent: 3.5,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5
        )

        func makeSig(
            fp: String,
            symbol: String,
            displayName: String? = nil,
            marketClass: MarketClass,
            timeframe: Timeframe,
            score: Double,
            generatedAt: TimeInterval,
            barClose: TimeInterval
        ) -> TradeSignal {
            TradeSignal(
                id: fp,
                fingerprint: fp,
                symbol: symbol,
                displayName: displayName ?? symbol,
                marketClass: marketClass,
                timeframe: timeframe,
                htfTimeframe: .h4,
                category: .strongSignal,
                direction: .long,
                tier: .highConviction,
                confidencePercent: score,
                regime: .trending,
                riskState: .safe,
                killzone: .newYork,
                htfBias: .long,
                generatedAtEpochSeconds: generatedAt,
                barCloseEpochSeconds: barClose,
                levels: levels,
                alignedStrategies: [],
                rejectionReasons: [],
                psychologyReport: psych,
                dataProvider: "TestFeed"
            )
        }

        let validOldHighScore = makeSig(
            fp: "fp-valid-old",
            symbol: "EUR/USD",
            marketClass: .forex,
            timeframe: .h1,
            score: 92.0,
            generatedAt: now - 600,
            barClose: now - 600
        )
        let validMidGold = makeSig(
            fp: "fp-valid-mid",
            symbol: "XAU/USD",
            displayName: "Gold Spot",
            marketClass: .metals,
            timeframe: .h1,
            score: 78.0,
            generatedAt: now - 200,
            barClose: now - 300
        )
        let validEur15m = makeSig(
            fp: "fp-eur-15m",
            symbol: "EUR/USD",
            marketClass: .forex,
            timeframe: .m15,
            score: 75.0,
            generatedAt: now - 100,
            barClose: now - 100
        )
        let invalidNewest = makeSig(
            fp: "fp-invalid-latest",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            score: 74.0,
            generatedAt: now - 30,
            barClose: now - 15_000
        )

        let quotes: [String: LivePriceQuote] = [
            "EUR/USD": LivePriceQuote(symbol: "EUR/USD", price: 100.00, asOfEpochSeconds: now - 5, sourceLabel: "Test", isStreaming: true),
            "XAU/USD": LivePriceQuote(symbol: "XAU/USD", price: 100.00, asOfEpochSeconds: now - 5, sourceLabel: "Test", isStreaming: true),
            "BTC/USDT": LivePriceQuote(symbol: "BTC/USDT", price: 100.00, asOfEpochSeconds: now - 5, sourceLabel: "Test", isStreaming: true)
        ]
        let tracked: Set<String> = ["EUR/USD", "XAU/USD", "BTC/USDT"]
        let pool = [validOldHighScore, validMidGold, validEur15m, invalidNewest]

        // 1. Latest First sorts strictly by signal generatedAtEpochSeconds descending (matching Given time),
        //    with barCloseEpochSeconds as secondary tiebreaker so latest-scan signals appear at the top.
        let latestAll = SignalFeedOrganizer.organize(
            signals: pool,
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: false,
            groupByPair: false,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now,
            sortOrder: .latest
        )
        XCTAssertEqual(latestAll.entries.map(\.id), ["fp-invalid-latest", "fp-eur-15m", "fp-valid-mid", "fp-valid-old"])

        // 2. Latest First + Active Only hides invalid while keeping latest remaining order
        let latestActiveOnly = SignalFeedOrganizer.organize(
            signals: pool,
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: true,
            groupByPair: false,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now,
            sortOrder: .latest
        )
        XCTAssertEqual(latestActiveOnly.entries.map(\.id), ["fp-eur-15m", "fp-valid-mid", "fp-valid-old"])
        XCTAssertEqual(latestActiveOnly.hiddenInvalidCount, 1)

        // 3. Latest First + Group by Pair preserves latest pair order and picks latest TF per pair
        let latestGrouped = SignalFeedOrganizer.organize(
            signals: pool,
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: false,
            groupByPair: true,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now,
            sortOrder: .latest
        )
        XCTAssertEqual(latestGrouped.entries.map(\.id), ["fp-invalid-latest", "fp-eur-15m", "fp-valid-mid"])

        // 4. Valid First preserves validity ranking with valid highest-score on top & invalid sunk
        let validFirst = SignalFeedOrganizer.organize(
            signals: pool,
            quotesBySymbol: quotes,
            trackedSymbols: tracked,
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: false,
            groupByPair: false,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now,
            sortOrder: .validity
        )
        XCTAssertEqual(validFirst.entries.map(\.id), ["fp-valid-old", "fp-valid-mid", "fp-eur-15m", "fp-invalid-latest"])

        // 5. Pair search matching (blank, ticker, slashless, display name, market class, non-match)
        XCTAssertTrue(SignalFeedOrganizer.matchesPairQuery("", signal: validOldHighScore))
        XCTAssertTrue(SignalFeedOrganizer.matchesPairQuery("   ", signal: validOldHighScore))
        XCTAssertTrue(SignalFeedOrganizer.matchesPairQuery("eurusd", signal: validOldHighScore))
        XCTAssertTrue(SignalFeedOrganizer.matchesPairQuery("EUR/USD", signal: validOldHighScore))
        XCTAssertTrue(SignalFeedOrganizer.matchesPairQuery("gold", signal: validMidGold))
        XCTAssertTrue(SignalFeedOrganizer.matchesPairQuery("btc", signal: invalidNewest))
        XCTAssertTrue(SignalFeedOrganizer.matchesPairQuery(MarketClass.metals.displayName, signal: validMidGold))
        XCTAssertFalse(SignalFeedOrganizer.matchesPairQuery("btc", signal: validOldHighScore))
        XCTAssertFalse(SignalFeedOrganizer.matchesPairQuery("NVDA", signal: invalidNewest))
    }

    @MainActor
    func testStrategyTradesFilterMatchesBreakdownAndReconciledOutcomes() {
        let suiteName = "confluence.test.strategytrades.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore(defaults: defaults)
        let base: TimeInterval = 1_760_000_000
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Price-Action Proxies",
            whatHappened: "BOS",
            beginnerPsychology: "Chasing",
            proPsychology: "Accumulating",
            behavioralBadges: [],
            evidence: []
        )
        let levels = TradeLevels(
            entryLow: 99.90,
            entryHigh: 100.10,
            entryMid: 100.00,
            stopLoss: 99.00,
            tp1: 102.00,
            tp2: 103.50,
            riskPercent: 1.0,
            reward1Percent: 2.0,
            reward2Percent: 3.5,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5
        )
        let bosContrib = StrategyContribution(
            id: StrategyID.ictBos.rawValue,
            name: "ICT BOS",
            group: .ictSmc,
            direction: .long,
            weight: 1.0,
            historicalWinRate: 0.6,
            detail: "BOS"
        )

        let strongWinSig = TradeSignal(
            id: "fp-bos-strong-win",
            fingerprint: "fp-bos-strong-win",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 82.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: base,
            barCloseEpochSeconds: base,
            levels: levels,
            alignedStrategies: [bosContrib],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "TestFeed"
        )
        let weakLossSig = TradeSignal(
            id: "fp-bos-weak-loss",
            fingerprint: "fp-bos-weak-loss",
            symbol: "QQQ",
            displayName: "QQQ",
            marketClass: .stocks,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .weakSignal,
            direction: .long,
            tier: .weakFiltered,
            confidencePercent: 61.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: base + 3600,
            barCloseEpochSeconds: base + 3600,
            levels: levels,
            alignedStrategies: [bosContrib],
            rejectionReasons: ["Below strong threshold"],
            psychologyReport: psych,
            dataProvider: "TestFeed"
        )
        store.upsertSignal(strongWinSig)
        store.upsertSignal(weakLossSig)

        let strongWinOutcome = SignalOutcomeRecord(
            signalId: strongWinSig.fingerprint,
            symbol: strongWinSig.symbol,
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.82,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 1.9,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 7200,
            timeframe: .h1,
            riskRewardRatio: 2.0,
            entryBarCloseEpochSeconds: base,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: base + 3600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
        let weakLossOutcome = SignalOutcomeRecord(
            signalId: weakLossSig.fingerprint,
            symbol: weakLossSig.symbol,
            marketClass: .stocks,
            category: .weakSignal,
            direction: .long,
            predictedProbability: 0.61,
            status: .hitSL,
            netReturnPercent: -1.0,
            rMultiple: -1.0,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 10800,
            timeframe: .h1,
            riskRewardRatio: 2.0,
            entryBarCloseEpochSeconds: base + 3600,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: base + 7200,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
        store.updateOutcome(strongWinOutcome)
        store.updateOutcome(weakLossOutcome)

        let coordinator = MarketScannerCoordinator(settings: settings, store: store)
        let strongFilter = settings.buildCalibrationFilterConfig()
        XCTAssertTrue(strongFilter.excludeLegacyImmediateFill)

        // Under Strong-Only filter, trades list and breakdown MUST match 1W / 0L (excluding Weak/Filtered loss)
        let strongTrades = coordinator.trades(forStrategyId: StrategyID.ictBos.rawValue, filter: strongFilter)
        let strongBreakdown = coordinator.strategyBreakdown(forStrategyId: StrategyID.ictBos.rawValue, filter: strongFilter)
        XCTAssertEqual(strongTrades.map(\.fingerprint), ["fp-bos-strong-win"])
        XCTAssertEqual(strongBreakdown?.wins, 1)
        XCTAssertEqual(strongBreakdown?.losses, 0)

        // Under All Signals scope, BOTH trades appear and the header breakdown dynamically reflects 1W / 1L (50%)
        let allScopeFilter = CalibrationFilterConfig(
            winDefinition: strongFilter.winDefinition,
            categoryScope: .allEvaluated,
            minimumConfidencePercent: 0.0,
            minimumRiskReward: 0.0,
            excludeLegacyImmediateFill: true
        )
        let allTrades = coordinator.trades(forStrategyId: StrategyID.ictBos.rawValue, filter: allScopeFilter)
        let allBreakdown = coordinator.strategyBreakdown(forStrategyId: StrategyID.ictBos.rawValue, filter: allScopeFilter)
        XCTAssertEqual(allTrades.count, 2)
        XCTAssertEqual(allBreakdown?.wins, 1)
        XCTAssertEqual(allBreakdown?.losses, 1)
        XCTAssertEqual(allBreakdown?.winRate ?? -1, 0.5, accuracy: 1e-6)
    }

    @MainActor
    func testStrategyTradesDeduplicatesFingerprintAndCanonicalJournalEntries() {
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        let barClose: TimeInterval = 1_781_100_000
        let barOpen: TimeInterval = barClose - 3_600

        let levels = TradeLevels(
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 99.0,
            tp1: 102.0,
            tp2: 103.5,
            riskPercent: 1.0,
            reward1Percent: 2.0,
            reward2Percent: 3.5,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5,
            isTP2Enabled: true
        )
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Test",
            whatHappened: "Dedup test",
            beginnerPsychology: "B",
            proPsychology: "P",
            behavioralBadges: [],
            evidence: []
        )
        let bosContrib = StrategyContribution(
            id: StrategyID.ictBos.rawValue,
            name: "ICT BOS",
            group: .ictSmc,
            direction: .long,
            weight: 1.0,
            historicalWinRate: 0.6,
            detail: "BOS"
        )

        let fp = ConfluenceScorer.makeFingerprint(
            symbol: "BTC/USDT",
            timeframe: .h1,
            category: .strongSignal,
            direction: .long,
            barCloseEpochSeconds: barClose
        )
        let sig = TradeSignal(
            id: fp,
            fingerprint: fp,
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 84.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: barClose + 45,
            barCloseEpochSeconds: barClose,
            levels: levels,
            alignedStrategies: [bosContrib],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "Binance",
            matchedStrategyIDs: [.ictBos]
        )
        store.upsertSignal(sig)

        let outcome = SignalOutcomeRecord(
            signalId: fp,
            symbol: sig.symbol,
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.84,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 1.9,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: barClose + 7_200,
            timeframe: .h1,
            riskRewardRatio: 2.0,
            entryBarCloseEpochSeconds: barClose,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: barClose + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
        store.updateOutcome(outcome)

        let canonicalKey = CanonicalSignalKey.make(for: sig)
        let matchingJournal = TrackedJournalTrade(
            id: canonicalKey,
            symbol: sig.symbol,
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTP1,
            score: 84.0,
            signalBarTimestamp: barOpen,
            entryZoneLow: levels.entryLow,
            entryZoneHigh: levels.entryHigh,
            entryPrice: levels.entryMid,
            fillPrice: levels.entryMid,
            stopLoss: levels.stopLoss,
            target1: levels.tp1,
            target2: levels.tp2,
            isTP2Enabled: true,
            currentPrice: levels.tp1,
            realizedR: 1.9,
            isWinLocked: true,
            createdAt: barClose + 45,
            filledAt: barClose + 3_600,
            tp1HitAt: barClose + 7_200,
            closedAt: barClose + 7_200,
            lastEvaluatedAt: barClose + 7_200,
            matchedStrategyIDs: [StrategyID.ictBos.rawValue],
            canonicalKey: canonicalKey
        )
        // Also add a genuine journal-only (live-tick expired) row that must be excluded under Counted filter
        let expiredCanonical = CanonicalSignalKey.make(
            symbol: "ETH/USDT",
            timeframe: .h1,
            section: .strongSignals,
            direction: .long,
            closedBarEpochSeconds: barClose + 3_600
        )
        let expiredJournalOnly = TrackedJournalTrade(
            id: expiredCanonical,
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .expired,
            score: 81.0,
            signalBarTimestamp: barClose,
            entryZoneLow: levels.entryLow,
            entryZoneHigh: levels.entryHigh,
            entryPrice: levels.entryMid,
            stopLoss: levels.stopLoss,
            target1: levels.tp1,
            target2: levels.tp2,
            isTP2Enabled: true,
            currentPrice: levels.entryMid,
            createdAt: barClose + 3_620,
            closedAt: barClose + 7_200,
            lastEvaluatedAt: barClose + 7_200,
            matchedStrategyIDs: [StrategyID.ictBos.rawValue],
            canonicalKey: expiredCanonical,
            forensics: JournalForensicsPayload(exitTriggerType: "live_tick_expired")
        )
        _ = store.upsertTrackedJournalEntries([matchingJournal, expiredJournalOnly])

        let coordinator = MarketScannerCoordinator(settings: settings, store: store)
        let countedFilter = settings.buildCalibrationFilterConfig()
        let trades = coordinator.trades(forStrategyId: StrategyID.ictBos.rawValue, filter: countedFilter)
        XCTAssertEqual(trades.count, 1, "Matching makeFingerprint signal/outcome and CanonicalSignalKey journal entry must deduplicate to 1 row")
        XCTAssertEqual(trades.first?.fingerprint, fp)
    }

    @MainActor
    func testBackupMergeDoesNotRegressResolvedOutcomeWhenSignalAndLedgerDeleted() throws {
        let store = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        let base: TimeInterval = 1_781_100_000
        let fp = "BTC/USDT|1H|Strong Signal|Long|494750"

        // Only a decoupled PersistedOutcomeRecord (.hitTP1) exists locally (signal card & ledger row deleted)
        let resolvedLocal = SignalOutcomeRecord(
            signalId: fp,
            symbol: "BTC/USDT",
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.82,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 1.9,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 7_200,
            timeframe: .h1,
            riskRewardRatio: 2.0,
            entryBarCloseEpochSeconds: base,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: base + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
        store.updateOutcome(resolvedLocal)

        // Older backup contains the same signalId as .open (stale state)
        let staleBackupOutcome = SignalOutcomeRecord(
            signalId: fp,
            symbol: "BTC/USDT",
            marketClass: .crypto,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.82,
            status: .open,
            netReturnPercent: 0.0,
            rMultiple: 0.0,
            strategyIds: [StrategyID.ictBos.rawValue],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: nil,
            timeframe: .h1,
            riskRewardRatio: 2.0,
            entryBarCloseEpochSeconds: base,
            lifecycleStatus: .filled,
            filledAtEpochSeconds: base + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false
        )
        let archive = ConfluenceBackupArchive(
            appVersion: "2.0.0",
            settings: settings.payload,
            signals: [],
            outcomes: [staleBackupOutcome],
            tradeLedger: [],
            journalEntries: []
        )

        let archiveData = try BackupArchiveService.encodeRedactedArchiveData(archive)
        let summary = try BackupArchiveService.restoreArchive(
            from: archiveData,
            mode: .merge,
            settingsStore: settings,
            dataStore: store
        )
        XCTAssertEqual(summary.outcomesImported, 0)
        let persisted = store.fetchOutcomeRecords().first { $0.signalId == fp }
        XCTAssertEqual(persisted?.status, .hitTP1, ".merge must never regress a resolved PersistedOutcomeRecord back to .open")
    }

    @MainActor
    func testSignalGivenTimeUpsertPreservationAndLatestFirstGenerationOrder() {
        // (a) formatSignalGivenTime uses generatedAtEpochSeconds when valid and falls back to barCloseEpochSeconds when <= 0
        let barClose: TimeInterval = 1_781_100_000   // 2026-06-10 14:00:00 UTC
        let generatedAt: TimeInterval = 1_781_100_600 // 2026-06-10 14:10:00 UTC
        let now: TimeInterval = generatedAt + 720     // 14:22:00 UTC (12m after generation, 22m after bar close)

        let fromGenerated = TimeDisplayFormatter.formatSignalGivenTime(
            generatedAtEpochSeconds: generatedAt,
            barCloseEpochSeconds: barClose,
            nowEpochSeconds: now,
            use24Hour: true,
            useUTC: true
        )
        XCTAssertEqual(fromGenerated, "Given 14:10 UTC (12m ago)")

        let fallbackZero = TimeDisplayFormatter.formatSignalGivenTime(
            generatedAtEpochSeconds: 0,
            barCloseEpochSeconds: barClose,
            nowEpochSeconds: now,
            use24Hour: true,
            useUTC: true
        )
        XCTAssertEqual(fallbackZero, "Given 14:00 UTC (22m ago)")

        let fallbackNaN = TimeDisplayFormatter.formatSignalGivenTime(
            generatedAtEpochSeconds: .nan,
            barCloseEpochSeconds: barClose,
            nowEpochSeconds: now,
            use24Hour: true,
            useUTC: true
        )
        XCTAssertEqual(fallbackNaN, "Given 14:00 UTC (22m ago)")

        // (b) Re-upserting an existing fingerprint preserves original generatedAtEpochSeconds
        let store = ConfluenceDataStore(inMemory: true)
        let levels = TradeLevels(
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 99.0,
            tp1: 102.0,
            tp2: 103.5,
            riskPercent: 1.0,
            reward1Percent: 2.0,
            reward2Percent: 3.5,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5,
            isTP2Enabled: true
        )
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Test",
            whatHappened: "Timestamp preservation",
            beginnerPsychology: "B",
            proPsychology: "P",
            behavioralBadges: [],
            evidence: []
        )
        let firstScanSig = TradeSignal(
            id: "fp-preserve-gen",
            fingerprint: "fp-preserve-gen",
            symbol: "EUR/USD",
            displayName: "EUR/USD",
            marketClass: .forex,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 80.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: generatedAt,
            barCloseEpochSeconds: barClose,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "TestFeed"
        )
        store.upsertSignal(firstScanSig)

        let rescanSig = firstScanSig.withGeneratedAt(generatedAt + 1_800)
        let returned = store.upsertSignal(rescanSig)
        XCTAssertEqual(returned.generatedAtEpochSeconds, generatedAt, accuracy: 1e-6)
        let fetched = store.fetchSignals(limit: 10).first { $0.fingerprint == "fp-preserve-gen" }
        XCTAssertEqual(fetched?.generatedAtEpochSeconds ?? 0, generatedAt, accuracy: 1e-6)

        // (c) Latest First places a newer generatedAtEpochSeconds above an older one with identical barCloseEpochSeconds
        let olderSameBar = TradeSignal(
            id: "fp-same-bar-older",
            fingerprint: "fp-same-bar-older",
            symbol: "EUR/USD",
            displayName: "EUR/USD",
            marketClass: .forex,
            timeframe: .h4,
            htfTimeframe: .d1,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 85.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: barClose + 60,
            barCloseEpochSeconds: barClose,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "TestFeed"
        )
        let newerSameBar = TradeSignal(
            id: "fp-same-bar-newer",
            fingerprint: "fp-same-bar-newer",
            symbol: "GBP/USD",
            displayName: "GBP/USD",
            marketClass: .forex,
            timeframe: .h4,
            htfTimeframe: .d1,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 78.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: barClose + 600,
            barCloseEpochSeconds: barClose,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "TestFeed"
        )
        let quotes: [String: LivePriceQuote] = [
            "EUR/USD": LivePriceQuote(symbol: "EUR/USD", price: 100.0, asOfEpochSeconds: now - 5, sourceLabel: "Test", isStreaming: true),
            "GBP/USD": LivePriceQuote(symbol: "GBP/USD", price: 100.0, asOfEpochSeconds: now - 5, sourceLabel: "Test", isStreaming: true)
        ]
        let organized = SignalFeedOrganizer.organize(
            signals: [olderSameBar, newerSameBar],
            quotesBySymbol: quotes,
            trackedSymbols: ["EUR/USD", "GBP/USD"],
            calendarEvents: [],
            journalStatusByCanonical: [:],
            outcomeByFingerprint: [:],
            configuredMinimumRiskReward: 2.0,
            activeOnly: false,
            groupByPair: false,
            selectedTimeframeBySymbol: [:],
            nowEpochSeconds: now,
            sortOrder: .latest
        )
        XCTAssertEqual(organized.entries.map(\.id), ["fp-same-bar-newer", "fp-same-bar-older"])
    }

    @MainActor
    func testWave1Commit5TrapBackupDismissedSignalTTLAndTrapInvalidationReload() throws {
        // 1. TrapLogSnapshot backup & restore round-trip + backward-compatible decode when trapLogs absent
        let store = ConfluenceDataStore(inMemory: true)
        XCTAssertFalse(store.didFallbackToInMemory)
        let settings = AppSettingsStore()
        let base: TimeInterval = 1_776_175_200
        let trap = BehavioralTrap(
            id: "trap-bkp-1",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 60_000,
            extremePrice: 60_400,
            triggerBarIndex: 1,
            triggerEpochSeconds: base,
            state: .active,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.7,
            detail: "Swept 60k high",
            computedScore: 76,
            alignedPillarCount: 3
        )
        store.upsertTrapLog(trap: trap, timeframe: .h1, positioningContext: "OKX", candles: [], postTrapOutcome: .respected)
        let archive = BackupArchiveService.buildArchive(settings: settings.payload, store: store, appVersion: "2.0.0")
        XCTAssertEqual(archive.trapLogs.count, 1)
        let encoded = try BackupArchiveService.encodeRedactedArchiveData(archive)

        let targetStore = ConfluenceDataStore(inMemory: true)
        let targetSettings = AppSettingsStore()
        _ = try BackupArchiveService.restoreArchive(from: encoded, mode: .replace, settingsStore: targetSettings, dataStore: targetStore)
        let restoredTraps = targetStore.fetchTrapLogs()
        XCTAssertEqual(restoredTraps.count, 1)
        XCTAssertEqual(restoredTraps.first?.postTrapOutcome, .respected)

        // 2. Dismissed signal fingerprints persist across coordinator restart and prune entries older than 14 days
        let defaultsKey = MarketScannerCoordinator.dismissedSignalsDefaultsKey
        let prevDefaults = UserDefaults.standard.data(forKey: defaultsKey)
        defer {
            if let prevDefaults {
                UserDefaults.standard.set(prevDefaults, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey)

        let now = Date().timeIntervalSince1970
        let staleEntry: [String: TimeInterval] = [
            "fp-expired-15d": now - (15.0 * 86_400.0),
            "fp-fresh-2d": now - (2.0 * 86_400.0)
        ]
        UserDefaults.standard.set(try JSONEncoder().encode(staleEntry), forKey: defaultsKey)

        let coord1 = MarketScannerCoordinator(settings: settings, store: ConfluenceDataStore(inMemory: true))
        XCTAssertFalse(coord1.isSignalDismissed("fp-expired-15d"), "Dismissed fingerprints >14d old must expire")
        XCTAssertTrue(coord1.isSignalDismissed("fp-fresh-2d"), "Dismissed fingerprints within 14d must persist across restarts")

        coord1.deleteSignal(fingerprint: "fp-just-deleted")
        let coord2 = MarketScannerCoordinator(settings: settings, store: ConfluenceDataStore(inMemory: true))
        XCTAssertTrue(coord2.isSignalDismissed("fp-just-deleted"), "Newly deleted fingerprint must persist into next launch")

        // 3. Journal onStatsChanged reloads coordinator.trapLogs after trap invalidation
        let trapStore = ConfluenceDataStore(inMemory: true)
        trapStore.upsertTrapLog(trap: trap, timeframe: .h1, positioningContext: "OKX", candles: [], postTrapOutcome: .pending)
        let trapCoord = MarketScannerCoordinator(settings: settings, store: trapStore)
        XCTAssertEqual(trapCoord.trapLogs.first?.postTrapOutcome, .pending)
        let trapKey = "\(trap.symbol)|\(Timeframe.h1.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
        trapStore.invalidateTrapLog(trapKey: trapKey, at: base + 3_600)
        trapCoord.journalCoordinator.onStatsChanged?()
        XCTAssertEqual(trapCoord.trapLogs.first?.postTrapOutcome, .invalidated, "onStatsChanged must reload trapLogs from store")
    }

    @MainActor
    func testTakenTradeRecordAdditivePersistenceAndBackupV2BackwardCompatibility() throws {
        let store1 = ConfluenceDataStore(inMemory: true)
        let settings = AppSettingsStore()
        let key = "BTC/USDT|1h|strong_signals|long|1760003600"

        // 1. Toggle taken ON -> persists in additive TakenTradeRecord
        store1.setTakenTrade(canonicalKey: key, isTaken: true)
        XCTAssertEqual(store1.fetchTakenTrades().map(\.canonicalKey), [key])

        // 2. Round-trip backup export & restore preserves takenTrades
        let archive = BackupArchiveService.buildArchive(settings: settings.payload, store: store1, appVersion: "2.1.0")
        XCTAssertEqual(archive.takenTrades.count, 1)
        let encoded = try BackupArchiveService.encodeRedactedArchiveData(archive)

        let store2 = ConfluenceDataStore(inMemory: true)
        _ = try BackupArchiveService.restoreArchive(
            from: encoded,
            mode: .replace,
            settingsStore: settings,
            dataStore: store2
        )
        XCTAssertEqual(store2.fetchTakenTrades().map(\.canonicalKey), [key])

        // 3. Legacy v2 JSON omitting `takenTrades` still decodes cleanly with empty array
        var rawObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        rawObj.removeValue(forKey: "takenTrades")
        let legacyV2Data = try JSONSerialization.data(withJSONObject: rawObj)
        let decodedLegacy = try BackupArchiveService.decodeAndValidateArchive(from: legacyV2Data)
        XCTAssertTrue(decodedLegacy.takenTrades.isEmpty)
    }
}


