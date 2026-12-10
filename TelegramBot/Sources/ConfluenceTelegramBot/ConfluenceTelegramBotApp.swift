import Foundation
import ConfluenceTelegramBotCore

@main
struct ConfluenceTelegramBotApp {
    static func main() async {
        do {
            let config = try BotConfig.fromEnvironment()
            let healthBox = BotHealthSnapshotBox()
            let healthServer = RenderHealthServer(port: config.port) {
                healthBox.renderJSON()
            }
            try healthServer.startInBackground()
            print("[ConfluenceBot] Render health server listening on 0.0.0.0:\(config.port) (/ and /health)")

            let http = CloudHTTPClient(timeoutSeconds: 40)
            let telegram = TelegramAPIClient(token: config.botToken, http: http)
            let feeds = CloudMarketFeeds(http: http)
            let controller = BotController(
                config: config,
                telegram: telegram,
                feeds: feeds,
                healthBox: healthBox
            )
            await controller.start()
        } catch {
            let msg = "[ConfluenceBot] Fatal startup error: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(msg.utf8))
            exit(1)
        }
    }
}
