# Confluence Telegram Bot (24/7 Render Docker Web Service)

Runs Confluence's exact pure-Swift 6 [`Packages/SignalEngine`](../Packages/SignalEngine) (including `1H` Main HTF bias and the dedicated `1m / 3m / 5m` Scalping Desk engine) as a private 24/7 Telegram bot.

## Features
- **Private Access:** Strictly gated to `ALLOWED_TELEGRAM_USER_ID` — messages and button taps from any other Telegram user ID are silently ignored.
- **Interactive Inline Menus (`/start`, `/menu`, `/scan`, `/scalp`, `/main`):**
  - Switch between **Main Scanner** (`15m / 30m / 1H` entry with `1H / 4H / 1D` HTF bias) and **Scalp Desk** (`1m / 3m / 5m` entry with `5m / 15m / 30m / 1H` HTF bias + recommended pairings `1m→15m`, `3m→15m`, `5m→1H`).
  - Toggle **Single Pair** (with interactive pair picker) vs **All Active Pairs**.
- **Live Auto-Alerts:** Toggleable directly from Telegram; runs on a clean schedule and pushes deduplicated Strong Signal & Trap Alerts with Direction, Score, Entry, SL, TP1/TP2, R:R, and a direct TradingView chart button.
- **Cloud-Safe Feeds:** Crypto defaults to **OKX → Bybit → Kraken** (avoiding Binance cloud IP geo-blocks) and **Yahoo Finance** for Forex, Gold, Indices, and Stocks (with causal `1m → 3m` aggregation for `3m` scalps).
- **Render Health Server:** Listens on `0.0.0.0:$PORT` (default `10000`) and returns `200 OK` JSON on `/` and `/health`.

## Deploying on Render (Free Docker Web Service)
1. In Render, click **New + → Web Service** and connect `Zayn9815/Confluence` on branch `feat/telegram-bot`.
2. Set **Runtime** to **Docker** (it automatically uses the root `Dockerfile`).
3. Set **Instance Type** to **Free**.
4. Add **Environment Variables**:
   - `TELEGRAM_BOT_TOKEN` — your bot token from `@BotFather`
   - `ALLOWED_TELEGRAM_USER_ID` — your numeric Telegram user ID (from `@userinfobot`)
   - *(Optional)* `AUTO_ALERTS_ON_START` = `true` (default `false`)
   - *(Optional)* `AUTO_SCAN_INTERVAL_MINUTES` = `15`
   - *(Optional)* `SCALP_AUTO_SCAN_INTERVAL_MINUTES` = `5`
5. Set **Health Check Path** to `/health`.
6. *(Optional 24/7 Keep-Awake)* Point a free uptime pinger (e.g., UptimeRobot or cron-job.org) at `https://<your-render-service>.onrender.com/health` every 10–14 minutes.
