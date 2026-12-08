# Confluence — Engineering & Agent Rules (`AGENTS.md`)

> Read `AGENTS.md` and `PROGRESS.md` first in every session.

## 1. Product Identity & Hard Boundaries
- **App Display Name:** `Confluence` (Subtitle: `Confluence Terminal`)
- **Bundle Identifier:** `com.bilal.confluence`
- **Target Platform:** Native iOS 17+ (`Swift 6` + `SwiftUI`), unsigned `Confluence.ipa` built on GitHub Actions `macos-15-intel`.
- **Developer Credit (Settings -> About):** `Developer : Bilal`
- **Links (Settings -> About):** Developer Profile `https://github.com/Zayn9815` + Project Repository `https://github.com/Zayn9815/Confluence`.
- **Read-Only Analysis Only:** Never add order execution, brokerage write endpoints, or trading/exchange private keys.

## 2. Two-Layer Architecture & Portability Rules
1. **`Packages/SignalEngine` (Pure Swift 6, Foundation-only):**
   - ZERO `SwiftUI`, `UIKit`, `Combine`, `AVFoundation`, `CoreHaptics`, or `SwiftData` imports.
   - 100% deterministic, strictly causal, non-repainting.
   - All public models conform to `Codable`, `Sendable`, `Equatable`, and align with `Specs/schemas/*.json` for future 1:1 Kotlin/Android parity.
   - **Code owns ALL numbers:** Entry Zone, Stop Loss, TP1, TP2, % risk, % gain, R:R, Confidence %, and regime/risk gating are computed exclusively in deterministic Swift code.
2. **Optional Multi-Provider AI Judge (`AIJudgeClient`: `GeminiJudgeClient`, `OpenAICompatibleJudgeClient`):**
   - Supports Google Gemini (`gemini-4-hydrogen`, `x-goog-api-key`), DeepSeek (`deepseek-flash` / `deepseek-v4-pro`, `Authorization: Bearer`, `thinking: {type: "disabled"}`, `response_format: {type: "json_object"}`), and OpenRouter (`Authorization: Bearer`, `:free` tagging). Keys are stored per-provider in `KeychainStore`, sent exclusively in HTTPS headers (never query params, never logged), and scrubbed by `SecretRedactor` (including `sk-` and `sk-or-` tokens). Shared daily call cap applies across all providers.
   - App MUST function 100% natively with AI OFF.
   - AI can NEVER override hard code risk limits, `crisis` suppression, confluence gate (`>= 3`), or numeric Stop loss / Target 1 / Target 2 levels.
   - Hard confirmation rule in code: badge = Confirmed ONLY when `agree == true && setupQuality >= 2 && confidence >= threshold && riskState == .safe`.

## 3. Causality, Hygiene & Zero-Mock-Data Invariants
- **Closed-Candle Anti-Repainting & Display-Only Forming Bar:** Drop any open/forming bar (`closeTime > serverNow` or exchange `confirm == "0"` or `isOpen == true`) before running detectors. Live forming candles (`LiveCandleAggregator` / `LivePriceService`) are **strictly display-only** for live chart rendering and NEVER enter `SignalEngine` or `CandleHygieneEngine`.
- **Prefix Invariance:** Every detector (`CausalICTDetector`, `CandlestickPatternDetector`, `TrendMomentumDetector`, `TrapLifecycleEngine`) MUST produce identical output at bar `t` whether given bars `0...t` or `0...N`.
- **No Fake Data in UI:** Never hardcode mock signals, fake win-rates, or fabricated news prints in production views. Empty states must honestly guide the user to run a live scan.
- **OTC Volume Honesty:** When an OTC/FX feed has no real volume (`volume == 0` or missing), store `volume: nil` and report `RVOL = N/A` (never fake `0`).
- **Economic Calendar Safety:**
  - `actual == nil` means unpublished — NEVER coerce `nil` to `0`.
  - `timeMode != .exact` suppresses countdown timers and local pre-news notifications.
  - Forex Factory fallback must enforce >= 60-minute refresh cooldown, 24-hour disk cache fallback, and validate HTTP `Content-Type` + leading `[` to reject HTTP 200 HTML `"Request Denied"` responses.
  - Respect iOS's 64-notification queue limit by capping pre-news notifications at a strict 40-slot budget (`confluence.prenews.*`).
- **OKX OI UTC Alignment:** Always request `period=1Dutc` (never `1D`) for daily OI bars; respect 1,440-point cap.
- **CFTC COT Lookahead Guard:** COT Tuesday snapshots are only observable after Friday 20:30 UTC release.
- **Zero Build-Time Secret Injection:** Never inject API keys into `Info.plist` or the `.ipa` bundle. All optional user keys (Twelve Data, Gemini, DeepSeek, OpenRouter, Finnhub) come exclusively from user entry in `KeychainStore`. CI (`build-ipa.yml`) and Simulator tests fail if built `Info.plist` contains `ConfluenceDefaultTwelveDataKey` or any key-like string.
- **DST-Correct Sessions & Algorithmic Market Holidays (`MarketHolidayCalendar`):**
  - Killzones anchor strictly to `Europe/London` (London `07:00–10:00`), `America/New_York` (NY `07:00–10:00`, London Close `10:00–12:00`), and `UTC` (Asian `00:00–07:00`, yielding `06:00 UTC` to London during BST).
  - Algorithmic NYSE full holidays + 13:00 ET early closes (Gregorian Easter / Good Friday + weekend observance rules). Index CFDs (`US500`, `NAS100`) and Metals (`XAU/USD`) treat Good Friday, Christmas, and New Year's Day as closed, and US early closes as closed/limited after 13:00 ET.
  - Yahoo Finance `1D` bars for US stocks and US equity ETFs (`SPY`, `QQQ`, etc.) close at `16:00 ET` (`13:00 ET` on NYSE early-close days), never midnight UTC.
- **Signal Fill Lifecycle, Full TP1 R & Pessimistic Same-Bar Resolution (`EntryFillPolicy`, `PassiveOutcomeEvaluator`, `SignalJournalEngine`):**
  - **Immediate In-Zone Entry:** If live price (or signal-bar close) is already inside `[entryLow, entryHigh]` when the signal is generated, the trade enters immediately (`immediate_zone_fill`). Otherwise it starts `.pending` and must intersect `[entryLow, entryHigh]` within the timeframe fill window (`15m: 16`, `30m: 12`, `1H: 12`, `4H: 6`, `1D: 3` bars). Pre-fill close beyond SL or TP1 touch without fill marks `.invalidated`; fill-window expiry marks `.notFilled`. Both are excluded from the headline Win Rate denominator.
  - **Full TP1 Net R (Forward-Only):** Once TP1 is hit strictly after the signal timestamp, the trade books **100% TP1 Net R** (`leg1NetR`) as a locked WIN — even if price later pulls back to SL or continues to TP2 (a TP2 touch is informational only). `enableTP2Target` defaults to `false`; legacy decoded rows without `forensics.tp2UserEnabled == true` normalize to `isTP2Enabled == false`. Already-closed historical trades keep their stored `realizedR`.
  - **Fill-Bar & Post-Fill Rules:** On a delayed fill bar, check **SL only** (pessimistic); TP1/TP2 checks begin strictly on the next closed bar. For `immediate_zone_fill`, app-closed closed-bar catch-up counts TP1 on the first post-signal bar if SL was not hit on that bar (same-bar SL + TP always resolves pessimistically as **SL first**).
  - **Fair Live-Tick Tracking & Timestamp Guard:** `SignalJournalEngine.evaluateLiveTick` counts both live-tick wins and losses fairly, strictly requiring the real quote timestamp `quote.asOfEpochSeconds > max(signalBarClose, entry.createdAt)` so stale pre-signal ticks can never trigger premature fills or exits.
  - **Multi-Timeframe Reconciliation:** Open outcomes and Journal trades are reconciled across non-active timeframes during scans and foreground resumes so switching the chart/scanner timeframe never strands open trades.
  - **Dual Calibration Stats (`PassiveOutcomeEvaluator`):** Headline Calibration reports **Closed-Candle Win Rate** (re-deriving closed-candle outcomes from stored candles where possible instead of dropping live-tick trades, with explicit `n`, Wilson 95% CI, and any un-rederived live-tick exclusion disclosure) alongside an **"Incl. live ticks"** Win Rate stat. Pre-v1.4 records lacking `lifecycleStatus` decode as `legacy-immediate-fill` and are excluded from the fixed headline Win Rate (`CalibrationFilterConfig.headlineFixed`).
- **Automatic Signal Journal, Taken Trades & Soft Streak Advisory (`SignalJournalEngine`, `TakenTradeStats`, `TakenTradeRecord`):**
  - 100% automatic tracking across 3 sections (`Strong Signals`, `Weak & Filtered`, `Trap Alerts`) with zero manual trade placement, preserving the locked-WIN invariant after TP1.
  - 1-tap **"I took"** toggle on Signal & Journal cards persists in purely additive 14th SwiftData table `TakenTradeRecord` (included in backups with v2 backward compatibility and CSV column 46 `user_took_trade`). `My Win Rate` (with Wilson 95% CI), `My Avg R`, `My Drawdown`, and the soft display-only Streak Advisory compute strictly from taken trades and NEVER suppress signals, auto-tracking, or calibration.
- **Opt-In Regime Freezes, Rule-Cost Shadow Lab & Display-Only Backfire Critique (`RuleCostScorecard`, `SignalBackfireAnalyzer`):**
  - Optional skeptic regime freezes (`enableChopFreeze`, `enableShockCooldown`, `oneSignalPerCorrelatedCluster`) default to **OFF**; `RuleCostScorecard` grades blocked `Weak & Filtered` shadow outcomes by `VetoRuleID` (`netRSaved`).
  - Collapsed-by-default `"Why This Could Backfire"` critique on passing `SignalCardView`s is strictly display-only (never touches gates), always showing deterministic `SignalEngine` risk warnings plus an optional AI counter-case only when AI is enabled and within the shared daily cap.
- **Crypto Order Flow (`CryptoOrderFlowAdapter`, `LiveOrderFlowService`):**
  - Dynamically parses contract price multipliers (`1000`, `10000`, `1000000`, `1M`) from the resolved futures symbol and sanity-checks against spot mid (never a hardcoded meme-coin list); wired into both scanner signals and crypto News-to-Trade setups when enabled.
- **Score Honesty & Display-Only Calibration (`ConfidenceCalibrator`):**
  - Raw confluence scores (`0–100`) are labeled `Score` (not win probability) until `N >= 100` resolved filled trades activate walk-forward Platt scaling.
  - The `minimumConfidencePercent` gate ALWAYS evaluates the **RAW score**; calibrated probability is strictly display-only.
  - Every Win Rate displays sample size `n` and exact **Wilson 95% CI**.
- **Plain-English Settings Copy (`SettingsCopy.swift`):**
  - All user-facing Settings labels, subtitles, enum display strings, and `(i)` popover help text live in `Confluence/UI/Settings/SettingsCopy.swift`. Never rename `Codable` keys or enum raw values when updating display copy.

## 4. Swift 6, Dependencies & Battery Discipline
- Enable Swift 6 strict concurrency and warnings-as-errors on `SignalEngine`, `Confluence`, and `ConfluenceTests` targets.
- Pinned dependencies in `project.yml`:
  - `EmergeTools/Pow` pinned to commit `1b4b1dda28c50b95f0872927ee2226fe8b58950e` (fixes Swift 6.1+ `.pi` ambiguity in `1.0.5`).
  - `exyte/PopupView` from `5.0.9`.
  - Keychain storage uses native Swift 6 `Security.framework` (`KeychainStore`) — zero external dependency, no `unsafeFlags`.
  - Scan loading skeletons use native SwiftUI `NativeShimmerModifier` (honors `@Environment(\.accessibilityReduceMotion)` — zero third-party shimmer dependency).
- **Battery & Memory (iPhone 12 Discipline):** Foreground-only live price sockets (`LivePriceService` disconnects on `scenePhase != .active`, max 8 symbols LRU, Twelve Data strictly excluded), zero continuous idle animations, zero 3D SceneKit globe/textures, `LazyVStack` on feeds, pure SwiftUI `Canvas` for Signal Card mini-charts (throttled <= 1 Hz) and native `SwiftTradingViewAdapterView`, and `TradingViewWebAdapterView` instantiated lazily ONLY on full-screen sheet with a **30-second idle teardown**, active memory-warning cache trimming, strict `https` allowlist navigation policy, and `.completeFileProtection` cookie vault.
- **Audio:** Custom `.caf` files live at the root of `Confluence.app`. Use `AVAudioSession.Category.ambient` with `.mixWithOthers` so hardware mute switch is always respected.

## 5. Verification Checklist Before Shipping
1. `python3 scripts/verify_schema_and_ci_hygiene.py` passes 100% (Foundation-only `SignalEngine`, all 4 JSON schemas in `Specs/schemas/*.json`, `.caf` wiring, zero 3D globe remnants).
2. `swift test --package-path Packages/SignalEngine` passes 100% (including prefix-invariance causality, trap lifecycle, calendar/news edge cases, walk-forward replay net of fees/slippage, and Brier score).
3. GitHub Actions `.github/workflows/build-ipa.yml` on `macos-15-intel` succeeds: `xcodegen generate`, `xcodebuild test`, Release `iphoneos` build (`CODE_SIGNING_ALLOWED=NO`), bundle asset sanity check, and unsigned `Confluence.ipa` artifact upload.
4. Never commit API keys or secrets.
