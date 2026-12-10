import XCTest
import SignalEngine
@testable import ConfluenceTelegramBotCore

final class TelegramBotCoreTests: XCTestCase {
    func testPrivateUserAuthorizationAndEnvironmentParsing() throws {
        let env = [
            "TELEGRAM_BOT_TOKEN": "123456:TEST_SECRET_TOKEN",
            "ALLOWED_TELEGRAM_USER_ID": "987654321",
            "PORT": "10000",
            "AUTO_ALERTS_ON_START": "true"
        ]
        let cfg = try BotConfig.fromEnvironment(env)
        XCTAssertEqual(cfg.allowedUserID, 987_654_321)
        XCTAssertEqual(cfg.port, 10_000)
        XCTAssertTrue(cfg.autoAlertsOnStart)

        XCTAssertTrue(cfg.isAuthorized(userID: 987_654_321))
        XCTAssertFalse(cfg.isAuthorized(userID: 111_111_111))
        XCTAssertFalse(cfg.isAuthorized(userID: nil))

        // Secret scrubbing
        let scrubbed = SignalMessageFormatter.scrubSecrets("Error calling /bot123456:TEST_SECRET_TOKEN/getUpdates", token: cfg.botToken)
        XCTAssertFalse(scrubbed.contains("TEST_SECRET_TOKEN"))
        XCTAssertTrue(scrubbed.contains("[REDACTED]"))

        // Missing token fails fast
        XCTAssertThrowsError(try BotConfig.fromEnvironment(["ALLOWED_TELEGRAM_USER_ID": "123"]))
    }

    func testMainAndScalpHTFEnforcementInBotState() {
        var state = BotScannerState(mode: .main, mainEntryTF: .m15, mainHTFTF: .h1)
        XCTAssertEqual(state.currentEntryTF, .m15)
        XCTAssertEqual(state.currentHTFTF, .h1)

        // Switching Main entry to 1H must auto-bump Main HTF above 1H (to 4H)
        state.setEntryTimeframe(.h1)
        XCTAssertEqual(state.currentHTFTF, .h4)
        // Attempting to pick 1H HTF while on 1H entry is rejected
        XCTAssertFalse(state.setHTFTimeframe(.h1))
        XCTAssertEqual(state.currentHTFTF, .h4)
        XCTAssertTrue(state.setHTFTimeframe(.d1))
        XCTAssertEqual(state.currentHTFTF, .d1)

        // Switch to Scalp Desk: 1m/3m/5m entry, 5m/15m/30m/1H HTF
        state.mode = .scalp
        state.setEntryTimeframe(.m5)
        XCTAssertGreaterThan(state.currentHTFTF.seconds, Timeframe.m5.seconds)
        XCTAssertFalse(state.setHTFTimeframe(.m5))
        XCTAssertTrue(state.setHTFTimeframe(.m15))
        XCTAssertEqual(state.currentHTFTF, .m15)

        state.setEntryTimeframe(.m3)
        XCTAssertTrue(state.setHTFTimeframe(.m5))
        XCTAssertEqual(state.currentHTFTF, .m5)
    }

    func testTradingViewLinkBuilderAndAlertFormatting() {
        XCTAssertEqual(
            TradingViewLinkBuilder.chartURL(symbol: "BTC/USDT", timeframe: .m3),
            "https://www.tradingview.com/chart/?symbol=OKX:BTCUSDT&interval=3"
        )
        XCTAssertEqual(
            TradingViewLinkBuilder.chartURL(symbol: "XAU/USD", timeframe: .h1),
            "https://www.tradingview.com/chart/?symbol=OANDA:XAUUSD&interval=60"
        )
        XCTAssertEqual(
            TradingViewLinkBuilder.chartURL(symbol: "EUR/USD", timeframe: .m15),
            "https://www.tradingview.com/chart/?symbol=OANDA:EURUSD&interval=15"
        )
    }

    func testHealthSnapshotRendersValidJSON() throws {
        let box = BotHealthSnapshotBox()
        box.update(mode: .scalp, autoAlerts: true, lastScanEpoch: 1_760_000_000, totalScans: 4)
        let json = box.renderJSON()
        let data = Data(json.utf8)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["status"] as? String, "ok")
        XCTAssertEqual(obj["mode"] as? String, "scalp")
        XCTAssertEqual(obj["auto_alerts"] as? Bool, true)
        XCTAssertEqual(obj["total_scans"] as? Int, 4)
    }
}
