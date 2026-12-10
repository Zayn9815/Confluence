import Foundation
import SignalEngine

/// Thread-safe health snapshot read by `RenderHealthServer` without blocking the bot actor.
public final class BotHealthSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private let startedAt: TimeInterval = Date().timeIntervalSince1970
    private var mode: String = "main"
    private var autoAlerts: Bool = false
    private var lastScanISO: String = "never"
    private var totalScans: Int = 0

    public init() {}

    public func update(mode: BotDeskMode, autoAlerts: Bool, lastScanEpoch: TimeInterval?, totalScans: Int) {
        lock.lock()
        self.mode = mode.rawValue
        self.autoAlerts = autoAlerts
        if let ts = lastScanEpoch {
            self.lastScanISO = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: ts))
        }
        self.totalScans = totalScans
        lock.unlock()
    }

    public func renderJSON() -> String {
        lock.lock()
        let uptime = Int(max(0, Date().timeIntervalSince1970 - startedAt))
        let m = mode
        let auto = autoAlerts
        let scan = lastScanISO
        let count = totalScans
        lock.unlock()
        return #"{"status":"ok","service":"confluence-telegram-bot","uptime_seconds":\#(uptime),"mode":"\#(m)","auto_alerts":\#(auto),"total_scans":\#(count),"last_scan_utc":"\#(scan)"}"#
    }
}

/// Core Swift 6 actor managing private Telegram access, inline button menus, manual scans,
/// and toggleable deduplicated Live Auto-Alerts powered verbatim by `Packages/SignalEngine`.
public actor BotController {
    private let config: BotConfig
    private let telegram: TelegramAPIClient
    private let feeds: CloudMarketFeeds
    private let healthBox: BotHealthSnapshotBox

    private var state: BotScannerState
    private var isScanning: Bool = false
    private var lastScanEpoch: TimeInterval? = nil
    private var totalScans: Int = 0
    private var dedupHistory: [(fingerprint: String, symbol: String, direction: TradeDirection, epochSeconds: TimeInterval)] = []
    private var sentAutoFingerprints: Set<String> = []
    private var autoLoopTask: Task<Void, Never>? = nil

    public init(
        config: BotConfig,
        telegram: TelegramAPIClient,
        feeds: CloudMarketFeeds,
        healthBox: BotHealthSnapshotBox
    ) {
        self.config = config
        self.telegram = telegram
        self.feeds = feeds
        self.healthBox = healthBox
        self.state = BotScannerState(autoAlertsEnabled: config.autoAlertsOnStart)
        healthBox.update(mode: state.mode, autoAlerts: state.autoAlertsEnabled, lastScanEpoch: nil, totalScans: 0)
    }

    public func start() async {
        if state.autoAlertsEnabled {
            startAutoLoop()
        }
        print("[ConfluenceBot] Ready. Allowed user ID configured. Starting Telegram long-polling...")
        var nextOffset: Int64? = nil

        while !Task.isCancelled {
            do {
                let updates = try await telegram.getUpdates(offset: nextOffset, timeoutSeconds: 25)
                for update in updates {
                    nextOffset = update.update_id + 1
                    await handleUpdate(update)
                }
            } catch is CancellationError {
                break
            } catch {
                let safeErr = SignalMessageFormatter.scrubSecrets(error.localizedDescription, token: config.botToken)
                print("[ConfluenceBot] Poll error: \(safeErr)")
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    // MARK: - Private Access Gating & Routing

    private func handleUpdate(_ update: TGUpdate) async {
        if let msg = update.message {
            guard config.isAuthorized(userID: msg.from?.id) else {
                // Strictly ignore any unauthorized user ID
                return
            }
            let text = (msg.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            await handleCommand(text: text, chatID: msg.chat.id)
            return
        }

        if let cb = update.callback_query {
            guard config.isAuthorized(userID: cb.from.id) else {
                // Strictly ignore button taps from any other user ID
                return
            }
            let data = cb.data ?? ""
            let chatID = cb.message?.chat.id ?? config.allowedUserID
            let messageID = cb.message?.message_id
            await handleCallback(id: cb.id, data: data, chatID: chatID, messageID: messageID)
        }
    }

    private func handleCommand(text: String, chatID: Int64) async {
        let lower = text.lowercased()
        if lower == "/scan" {
            await runManualScan(chatID: chatID)
        } else if lower == "/status" {
            try? await telegram.sendMessage(chatID: chatID, htmlText: buildDashboardHTML(), replyMarkup: buildMainMenuKeyboard())
        } else if lower == "/scalp" {
            state.mode = .scalp
            syncHealth()
            try? await telegram.sendMessage(chatID: chatID, htmlText: buildDashboardHTML(), replyMarkup: buildMainMenuKeyboard())
        } else if lower == "/main" {
            state.mode = .main
            syncHealth()
            try? await telegram.sendMessage(chatID: chatID, htmlText: buildDashboardHTML(), replyMarkup: buildMainMenuKeyboard())
        } else {
            // /start, /menu, or any text opens the interactive control dashboard
            try? await telegram.sendMessage(chatID: chatID, htmlText: buildDashboardHTML(), replyMarkup: buildMainMenuKeyboard())
        }
    }

    private func handleCallback(id: String, data: String, chatID: Int64, messageID: Int64?) async {
        switch data {
        case "scan:now":
            await telegram.answerCallbackQuery(id: id, text: "Starting \(state.mode.displayName) scan…")
            await runManualScan(chatID: chatID)
            return

        case "mode:main":
            state.mode = .main
            syncHealth()
            await telegram.answerCallbackQuery(id: id, text: "Switched to Main Scanner")

        case "mode:scalp":
            state.mode = .scalp
            syncHealth()
            await telegram.answerCallbackQuery(id: id, text: "Switched to Scalp Desk")

        case "scope:toggle":
            state.scope = (state.scope == .allActive) ? .singlePair : .allActive
            await telegram.answerCallbackQuery(id: id, text: "Scope: \(state.scope.displayName)")

        case "auto:toggle":
            state.autoAlertsEnabled.toggle()
            if state.autoAlertsEnabled {
                startAutoLoop()
            } else {
                autoLoopTask?.cancel()
                autoLoopTask = nil
            }
            syncHealth()
            await telegram.answerCallbackQuery(id: id, text: "Auto-Alerts \(state.autoAlertsEnabled ? "ON" : "OFF")")

        case "menu:pairs":
            await telegram.answerCallbackQuery(id: id, text: "Pick a pair")
            if let messageID {
                try? await telegram.editMessageText(
                    chatID: chatID,
                    messageID: messageID,
                    htmlText: "<b>Select Pair for Single-Pair Scan</b>\nCurrent: <code>\(state.selectedSymbol)</code>",
                    replyMarkup: buildPairPickerKeyboard()
                )
            }
            return

        case "menu:home":
            await telegram.answerCallbackQuery(id: id)

        default:
            if data.hasPrefix("entry:") {
                let raw = String(data.dropFirst("entry:".count))
                if let tf = Timeframe(rawValue: raw) {
                    state.setEntryTimeframe(tf)
                    await telegram.answerCallbackQuery(id: id, text: "Entry TF: \(tf.displayLabel) (HTF \(state.currentHTFTF.displayLabel))")
                } else {
                    await telegram.answerCallbackQuery(id: id)
                }
            } else if data.hasPrefix("htf:") {
                let raw = String(data.dropFirst("htf:".count))
                if let tf = Timeframe(rawValue: raw) {
                    if state.setHTFTimeframe(tf) {
                        await telegram.answerCallbackQuery(id: id, text: "HTF Bias: \(tf.displayLabel)")
                    } else {
                        await telegram.answerCallbackQuery(id: id, text: "HTF must be > Entry (\(state.currentEntryTF.displayLabel))")
                    }
                } else {
                    await telegram.answerCallbackQuery(id: id)
                }
            } else if data.hasPrefix("pair:") {
                let sym = String(data.dropFirst("pair:".count))
                if WatchlistDefaults.descriptor(for: sym) != nil {
                    state.selectedSymbol = sym
                    state.scope = .singlePair
                    await telegram.answerCallbackQuery(id: id, text: "Selected \(sym)")
                } else {
                    await telegram.answerCallbackQuery(id: id)
                }
            } else {
                await telegram.answerCallbackQuery(id: id)
            }
        }

        if let messageID {
            try? await telegram.editMessageText(
                chatID: chatID,
                messageID: messageID,
                htmlText: buildDashboardHTML(),
                replyMarkup: buildMainMenuKeyboard()
            )
        } else {
            try? await telegram.sendMessage(chatID: chatID, htmlText: buildDashboardHTML(), replyMarkup: buildMainMenuKeyboard())
        }
    }

    // MARK: - Inline Keyboards & Dashboard

    private func buildDashboardHTML() -> String {
        let modeBadge = state.mode == .scalp ? "⚡ <b>Scalp Desk</b>" : "📡 <b>Main Scanner</b>"
        let scopeDesc = state.scope == .singlePair
            ? "Single Pair (<code>\(state.selectedSymbol)</code>)"
            : "All Active (<code>\(state.targetAssets().count) pairs</code>)"
        let autoDesc = state.autoAlertsEnabled
            ? "🟢 ON (every \(state.mode == .scalp ? config.scalpAutoScanIntervalMinutes : config.mainAutoScanIntervalMinutes)m)"
            : "⚪ OFF"
        let recHint: String = {
            guard state.mode == .scalp else { return "" }
            let rec = state.scalpEntryTF.recommendedScalpHTF
            return "\nRecommended Scalp HTF: <code>\(state.scalpEntryTF.displayLabel) → \(rec.displayLabel)</code>"
        }()

        return """
        <b>CONFLUENCE TERMINAL · BOT</b>
        Mode: \(modeBadge)
        Entry: <code>\(state.currentEntryTF.displayLabel)</code> · HTF Bias: <code>\(state.currentHTFTF.displayLabel)</code>\(recHint)
        Scope: \(scopeDesc)
        Live Auto-Alerts: \(autoDesc)
        Total Scans: <code>\(totalScans)</code>

        Tap any control below to switch timeframes, scope, or fire a live scan.
        """
    }

    private func buildMainMenuKeyboard() -> TGInlineKeyboardMarkup {
        let modeRow: [TGInlineKeyboardButton] = [
            TGInlineKeyboardButton(
                text: state.mode == .main ? "• Main Scanner" : "Main Scanner",
                callbackData: "mode:main"
            ),
            TGInlineKeyboardButton(
                text: state.mode == .scalp ? "• ⚡ Scalp Desk" : "⚡ Scalp Desk",
                callbackData: "mode:scalp"
            )
        ]

        let entryRow: [TGInlineKeyboardButton] = state.mode.entryTimeframes.map { tf in
            let active = (state.currentEntryTF == tf)
            return TGInlineKeyboardButton(
                text: active ? "▸ \(tf.displayLabel)" : tf.displayLabel,
                callbackData: "entry:\(tf.rawValue)"
            )
        }

        let htfRow: [TGInlineKeyboardButton] = state.mode.htfTimeframes.map { htf in
            let allowed = htf.seconds > state.currentEntryTF.seconds
            let active = (state.currentHTFTF == htf) && allowed
            let label: String
            if active {
                label = "HTF • \(htf.displayLabel)"
            } else if !allowed {
                label = "× \(htf.displayLabel)"
            } else {
                label = "HTF \(htf.displayLabel)"
            }
            return TGInlineKeyboardButton(text: label, callbackData: "htf:\(htf.rawValue)")
        }

        let scopeRow: [TGInlineKeyboardButton] = [
            TGInlineKeyboardButton(
                text: "Scope: \(state.scope.displayName)",
                callbackData: "scope:toggle"
            ),
            TGInlineKeyboardButton(
                text: "Pair: \(state.selectedSymbol)",
                callbackData: "menu:pairs"
            )
        ]

        let actionRow: [TGInlineKeyboardButton] = [
            TGInlineKeyboardButton(
                text: state.mode == .scalp ? "⚡ Scan Scalp Now" : "🔍 Scan Now",
                callbackData: "scan:now"
            ),
            TGInlineKeyboardButton(
                text: state.autoAlertsEnabled ? "🔔 Auto-Alerts: ON" : "🔕 Auto-Alerts: OFF",
                callbackData: "auto:toggle"
            )
        ]

        return TGInlineKeyboardMarkup(rows: [modeRow, entryRow, htfRow, scopeRow, actionRow])
    }

    private func buildPairPickerKeyboard() -> TGInlineKeyboardMarkup {
        var rows: [[TGInlineKeyboardButton]] = []
        let assets = WatchlistDefaults.assets
        var currentRow: [TGInlineKeyboardButton] = []
        for asset in assets {
            let label = (asset.symbol == state.selectedSymbol) ? "• \(asset.symbol)" : asset.symbol
            currentRow.append(TGInlineKeyboardButton(text: label, callbackData: "pair:\(asset.symbol)"))
            if currentRow.count == 3 {
                rows.append(currentRow)
                currentRow = []
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        rows.append([TGInlineKeyboardButton(text: "⬅️ Back to Menu", callbackData: "menu:home")])
        return TGInlineKeyboardMarkup(rows: rows)
    }

    // MARK: - Live Manual Scan & Auto-Alert Engine

    private func startAutoLoop() {
        autoLoopTask?.cancel()
        autoLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let intervalMins = await self.currentAutoIntervalMinutes()
                try? await Task.sleep(nanoseconds: UInt64(intervalMins) * 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await self.runAutoScanTick()
            }
        }
    }

    private func currentAutoIntervalMinutes() -> Int {
        state.mode == .scalp ? config.scalpAutoScanIntervalMinutes : config.mainAutoScanIntervalMinutes
    }

    private func runManualScan(chatID: Int64) async {
        guard !isScanning else {
            try? await telegram.sendMessage(chatID: chatID, htmlText: "⏳ A scan is already running. Please wait a few seconds.")
            return
        }
        let snapshot = state
        let assets = snapshot.targetAssets()
        try? await telegram.sendMessage(
            chatID: chatID,
            htmlText: "⏳ Running <b>\(snapshot.mode.displayName)</b> scan on <b>\(assets.count)</b> pair(s) (<code>\(snapshot.currentEntryTF.displayLabel) / HTF \(snapshot.currentHTFTF.displayLabel)</code>)…"
        )

        let outcome = await executeScan(snapshot: snapshot)
        let actionable = outcome.signals.filter { $0.category == .strongSignal || $0.category == .trapAlert }

        if actionable.isEmpty {
            let filteredCount = outcome.signals.filter { $0.category == .weakSignal }.count
            var summary = "✅ <b>\(snapshot.mode.displayName) Scan Complete</b> (<code>\(snapshot.currentEntryTF.displayLabel) / HTF \(snapshot.currentHTFTF.displayLabel)</code>)\n"
            summary += "Scanned: <code>\(outcome.succeededCount)/\(assets.count)</code> pairs · Strong/Trap setups: <b>0</b> · Filtered: <code>\(filteredCount)</code>"
            if let topWeak = outcome.signals.first {
                let reason = topWeak.rejectionReasons.first ?? "Below confluence threshold"
                summary += "\nTop filtered: <code>\(topWeak.symbol)</code> (Score \(Int(topWeak.confidencePercent.rounded()))) — <i>\(SignalMessageFormatter.escapeHTML(reason))</i>"
            }
            if !outcome.errors.isEmpty {
                summary += "\nFeed notes: <code>\(SignalMessageFormatter.escapeHTML(outcome.errors.prefix(2).joined(separator: " | ")))</code>"
            }
            try? await telegram.sendMessage(chatID: chatID, htmlText: summary, replyMarkup: buildMainMenuKeyboard())
            return
        }

        for sig in actionable.prefix(6) {
            let html = SignalMessageFormatter.formatSignalAlert(sig, mode: snapshot.mode, isAutoAlert: false)
            let tvURL = TradingViewLinkBuilder.chartURL(symbol: sig.symbol, timeframe: sig.timeframe)
            let kb = TGInlineKeyboardMarkup(rows: [[
                TGInlineKeyboardButton(text: "📈 Open \(sig.symbol) on TradingView", url: tvURL)
            ]])
            try? await telegram.sendMessage(chatID: chatID, htmlText: html, replyMarkup: kb)
        }
    }

    private func runAutoScanTick() async {
        guard state.autoAlertsEnabled, !isScanning else { return }
        let snapshot = state
        let outcome = await executeScan(snapshot: snapshot)
        let engineCfg = snapshot.buildEngineConfig()
        let now = Date().timeIntervalSince1970

        let actionable = outcome.signals.filter { $0.category == .strongSignal || $0.category == .trapAlert }
        for sig in actionable {
            if sentAutoFingerprints.contains(sig.fingerprint) { continue }
            let isDup = ConfluenceScorer.shouldSuppressDuplicate(
                fingerprint: sig.fingerprint,
                symbol: sig.symbol,
                direction: sig.direction,
                nowEpochSeconds: now,
                recentHistory: dedupHistory,
                cooldownSeconds: engineCfg.signalCooldownSeconds
            )
            if isDup { continue }

            sentAutoFingerprints.insert(sig.fingerprint)
            dedupHistory.append((sig.fingerprint, sig.symbol, sig.direction, now))
            if dedupHistory.count > 200 {
                dedupHistory.removeFirst(dedupHistory.count - 200)
            }
            if sentAutoFingerprints.count > 400 {
                sentAutoFingerprints.removeAll(keepingCapacity: true)
            }

            let html = SignalMessageFormatter.formatSignalAlert(sig, mode: snapshot.mode, isAutoAlert: true)
            let tvURL = TradingViewLinkBuilder.chartURL(symbol: sig.symbol, timeframe: sig.timeframe)
            let kb = TGInlineKeyboardMarkup(rows: [[
                TGInlineKeyboardButton(text: "📈 Open \(sig.symbol) on TradingView", url: tvURL)
            ]])
            try? await telegram.sendMessage(chatID: config.allowedUserID, htmlText: html, replyMarkup: kb)
        }
    }

    private struct ScanBatchOutcome: Sendable {
        let signals: [TradeSignal]
        let succeededCount: Int
        let errors: [String]
    }

    private func executeScan(snapshot: BotScannerState) async -> ScanBatchOutcome {
        isScanning = true
        defer {
            isScanning = false
            lastScanEpoch = Date().timeIntervalSince1970
            totalScans += 1
            syncHealth()
        }

        let assets = snapshot.targetAssets()
        let entryTF = snapshot.currentEntryTF
        let htfTF = snapshot.currentHTFTF
        let engineCfg = snapshot.buildEngineConfig()
        let feedRouter = self.feeds

        var results: [TradeSignal] = []
        var errors: [String] = []
        var okCount = 0

        let maxConcurrent = 3
        var nextIdx = 0

        await withTaskGroup(of: Result<TradeSignal?, Error>.self) { group in
            func enqueue() {
                guard nextIdx < assets.count else { return }
                let asset = assets[nextIdx]
                nextIdx += 1
                group.addTask {
                    do {
                        async let entryTask = feedRouter.fetchCandles(asset: asset, timeframe: entryTF, limit: 200)
                        async let htfTask = feedRouter.fetchCandles(asset: asset, timeframe: htfTF, limit: 200)
                        let (entryRes, htfRes) = try await (entryTask, htfTask)
                        let serverNow = max(entryRes.serverNowEpochSeconds, htfRes.serverNowEpochSeconds)

                        let output = SignalEngine.analyze(
                            asset: asset,
                            rawEntryCandles: entryRes.candles,
                            rawHTFCandles: htfRes.candles,
                            timeframe: entryTF,
                            htfTimeframe: htfTF,
                            config: engineCfg,
                            dataProvider: entryRes.providerName,
                            serverNowEpochSeconds: serverNow,
                            isLiveEvaluation: true
                        )
                        return .success(output.signal)
                    } catch {
                        return .failure(error)
                    }
                }
            }

            for _ in 0..<min(maxConcurrent, assets.count) { enqueue() }

            while let item = await group.next() {
                switch item {
                case .success(let maybeSig):
                    okCount += 1
                    if let sig = maybeSig {
                        results.append(sig)
                    }
                case .failure(let err):
                    errors.append(err.localizedDescription)
                }
                enqueue()
            }
        }

        results.sort { lhs, rhs in
            if lhs.category != rhs.category {
                let rank: (SignalCategory) -> Int = { cat in
                    switch cat {
                    case .strongSignal: return 0
                    case .trapAlert: return 1
                    case .weakSignal: return 2
                    }
                }
                return rank(lhs.category) < rank(rhs.category)
            }
            return lhs.confidencePercent > rhs.confidencePercent
        }

        return ScanBatchOutcome(signals: results, succeededCount: okCount, errors: errors)
    }

    private func syncHealth() {
        healthBox.update(
            mode: state.mode,
            autoAlerts: state.autoAlertsEnabled,
            lastScanEpoch: lastScanEpoch,
            totalScans: totalScans
        )
    }
}
