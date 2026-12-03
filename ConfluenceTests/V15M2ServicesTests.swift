import Foundation
import SwiftData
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
}

