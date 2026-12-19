# Confluence — Engineering & Agent Rules (`AGENTS.md`)

> Read `AGENTS.md` and `PROGRESS.md` first in every session.

## 1. Product Identity & Hard Boundaries
- **App Display Name:** `Confluence` (Subtitle: `Confluence Terminal`)
- **Bundle Identifier:** `com.bilal.confluence`
- **Target Platform:** Native iOS 17+ (`Swift 6` + `SwiftUI`), unsigned `Confluence.ipa` built on GitHub Actions `macos-latest`.
- **Developer Credit (Settings -> About):** `Developer : Bilal`
- **Links (Settings -> About):** Developer Profile `https://github.com/Zayn9815` + Project Repository `https://github.com/Zayn9815/Confluence`.
- **Read-Only Analysis Only:** Never add order execution, brokerage write endpoints, or trading/exchange private keys.

## 2. Two-Layer Architecture & Portability Rules
1. **`Packages/SignalEngine` (Pure Swift 6, Foundation-only):**
   - ZERO `Accelerate`, `SwiftUI`, `UIKit`, `Combine`, `AVFoundation`, `CoreHaptics`, `SwiftData`, or `WebKit` imports (enforced by `scripts/verify_schema_and_ci_hygiene.py`).
   - 100% deterministic, strictly causal, non-repainting.
   - All public models conform to `Codable`, `Sendable`, `Equatable`, and maintain 1:1 structural & enum parity with Draft 2020-12 JSON schemas (`Specs/schemas/*.json`, verified across all 17 structs, 23 enums, and live `JSONEncoder` fixtures) for future 1:1 Kotlin/Android parity.
   - **Code owns ALL numbers & verdicts:** Entry Zone, Stop Loss, TP1, TP2, % risk, % gain, planned & net-of-friction R:R (`TradeLevels.netRiskRewardRatio` / `effectiveRiskRewardRatio`), Confidence % & pre-trade gate margins (`GateMarginItem`, including single-bar impulse anti-double-counting, causal HTF dealing-range awareness, Pillar-2 same-wick dampening, and multiplicative `[0.80, 1.25]` Empirical Bayes reliability scaling), hysteretic regime/risk gating (`MarketRegimeClassifier` with 1-bar immediate `.crisis` fast trip), causal liquidity pools (`CausalLiquidityPoolDetector`), multi-timeframe consensus (`MTFConfluenceAnalyzer`), correlated portfolio heat (`PortfolioHeatEstimator`), execution forensics (`ExecutionForensicsAnalyzer`), live setup validity & session-paused TradFi countdowns (`TradeValidityEvaluator`, display/guidance-only), plain-English narratives (`SignalNarrativeBuilder`), and causal timestamp-anchored chart geometry (`StrategyChartEvidenceBuilder` / `StrategyChartEvidenceBundle`) are computed exclusively in deterministic Swift code.
2. **Optional Multi-Provider AI Judge (`AIJudgeClient`: `GeminiJudgeClient`, `OpenAICompatibleJudgeClient`):**
   - Supports Google Gemini (`gemini-4-hydrogen`, `x-goog-api-key`), DeepSeek (`deepseek-flash` / `deepseek-v4-pro`, `Authorization: Bearer`, `thinking: {type: "disabled"}`, `response_format: {type: "json_object"}`), and OpenRouter (`Authorization: Bearer`, `:free` tagging). Keys are stored per-provider in `KeychainStore`, sent exclusively in HTTPS headers (never query params, never logged), and scrubbed by `SecretRedactor` (including `sk-` and `sk-or-` tokens). Shared daily call cap applies across all providers.
   - App MUST function 100% natively with AI OFF.
   - AI can NEVER override hard code risk limits, `crisis` suppression, confluence gate (`>= 3`), or numeric Stop loss / Target 1 / Target 2 levels.
   - Hard confirmation rule in code (`TradeSignal.withAIJudgment` + `ReflexJudgment.isConfirmedByCodeRule`): badge = Confirmed ONLY when `judgment.isSchemaValid() && category == .strongSignal && riskState == .safe && regime != .crisis && direction != .neutral && judgment.direction == direction && judgment.regime.lowercased() != "crisis" && judgment.agree && judgment.setupQuality >= 2 && judgment.confidence >= threshold && judgment.riskState == .safe`.
3. **Modular App Service & Persistence Layer:**
   - `MarketScannerCoordinator` is a thin `@MainActor` facade over 6 focused collaborators (`ScanExecutionEngine`, `CalibrationAnalyticsStore`, `MacroNewsCoordinator`, `NotificationInboxStore`, `MarketDataCacheAndReplayService`, `BackgroundScanScheduler`).
   - SwiftData I/O executes off the main actor through `@ModelActor` `ConfluencePersistenceActor` returning strictly `Sendable` DTO snapshots (`ConfluenceSchemaV2_3`, 13 models + `ConfluenceMigrationPlan`; legacy `JournalEntry` remains in schema for migration/backup decoding without eager runtime fetches).
   - Optional TradingView web session cookies are encrypted at rest with AES-GCM using a device-only `KeychainStore` symmetric key, excluded from iCloud/iTunes backup, domain-validated, and cleared on sign-out.

## 3. Causality, Hygiene & Zero-Mock-Data Invariants
- **Closed-Candle Anti-Repainting, Display-Only Forming Bar & Sticky Live-Tick Quarantine:** Drop any open/forming bar (`closeTime > serverNow` or exchange `confirm == "0"` or `isOpen == true`) before running detectors. Live forming candles (`LiveCandleAggregator` / `LivePriceService`) are **strictly display-only** for live chart rendering and NEVER enter `SignalEngine`, `CandleHygieneEngine`, or `PassiveOutcomeEvaluator`. Any journal resolution touched by a live tick carries sticky `touchedByLiveTick` quarantine so it is permanently excluded from `PassiveOutcomeEvaluator`, `ConfidenceCalibrator`, and `WinRateBreakdown.cryptoOrderFlowEdgeDelta` even after subsequent closed-bar reconciliation.
- **Prefix Invariance:** Every detector and causal engine stage (`CausalICTDetector`, `CandlestickPatternDetector`, `TrendMomentumDetector`, `TrapLifecycleEngine`, `MarketRegimeClassifier`, `PositioningAnalyzer` with `isLiveEvaluation: false`, and end-to-end `SignalEngine.analyze` / `SignalEngine.evaluateSanitized`) MUST produce identical output at bar `t` whether given bars `0...t` or `0...N`.
- **No Fake Data in UI:** Never hardcode mock signals, fake win-rates, or fabricated news prints in production views. Empty states must honestly guide the user to run a live scan.
- **OTC Volume Honesty:** When an OTC/FX feed has no real volume (`volume == 0` or missing), store `volume: nil` and report `RVOL = N/A` (never fake `0`).
- **Economic Calendar Safety:**
  - `actual == nil` means unpublished — NEVER coerce `nil` to `0`.
  - `timeMode != .exact` suppresses countdown timers and local pre-news notifications.
  - Forex Factory fallback must enforce >= 60-minute refresh cooldown, 24-hour disk cache fallback, and validate HTTP `Content-Type` + leading `[` to reject HTTP 200 HTML `"Request Denied"` responses.
  - High-impact 30-second release actuals polling booster (`EconomicCalendarService.fetchBiquoteActualsUpdate` / `MacroNewsCoordinator.pollForReleaseActualsIfDue`) is strictly **`biquote.io`-only** and must NEVER trigger Forex Factory refreshes.
  - Respect iOS's 64-notification queue limit by capping pre-news notifications at a strict 40-slot budget (`confluence.prenews.*`).
- **Multi-Venue Crypto Positioning & OKX OI UTC Alignment:** Always request `period=1Dutc` (never `1D`) for daily OI bars; respect 1,440-point cap. `CryptoPositioningRouter` fails over from OKX to Bybit/Binance Futures with 30-minute geoblock (HTTP 403/451) and 429 cooldowns, while live top-trader/retail ratios remain strictly anti-lookahead (`nil` when `isLiveEvaluation == false`).
- **CFTC COT Lookahead Guard:** COT Tuesday snapshots (including BTC & ETH CME contracts) are only observable after Friday 20:30 UTC release.
- **Zero Build-Time Secret Injection:** Never inject API keys into `Info.plist` or the `.ipa` bundle. All optional user keys (`Gemini`, `DeepSeek`, `OpenRouter`, `Finnhub`, plus the device-only AES-GCM key for the TradingView cookie vault) live exclusively in `KeychainStore`. CI (`build-ipa.yml`), `verify_schema_and_ci_hygiene.py`, and Simulator tests fail if built `Info.plist` or bundled plist/JSON files contain `ConfluenceDefaultTwelveDataKey` or any key-like string.
- **DST-Correct Sessions & Algorithmic Market Holidays (`MarketHolidayCalendar`):**
  - Killzones anchor strictly to `Europe/London` (London `07:00–10:00`), `America/New_York` (NY `07:00–10:00`, London Close `10:00–12:00`), and `UTC` (Asian `00:00–07:00`, yielding `06:00 UTC` to London during BST).
  - Algorithmic NYSE full holidays + 13:00 ET early closes (Gregorian Easter / Good Friday + weekend observance rules). Index CFDs (`US500`, `NAS100`) and Metals (`XAU/USD`) treat Good Friday, Christmas, and New Year's Day as closed, and US early closes as closed/limited after 13:00 ET.
- **Signal Fill Lifecycle & Pessimistic Same-Bar Resolution (`PassiveOutcomeEvaluator`):**
  - Signals start `.pending` and must intersect `[entryLow, entryHigh]` within the timeframe fill window (`15m: 16`, `30m: 12`, `1H: 12`, `4H: 6`, `1D: 3` bars). Pre-fill close beyond SL or TP1 touch without fill marks `.invalidated`; fill-window expiry marks `.notFilled`. Both are excluded from the headline Win Rate denominator.
  - **Fill-Bar Rule:** On the fill bar itself, check **SL only** (pessimistic). TP1/TP2 checks begin strictly on the **next closed bar**.
  - **Same-Bar Post-Fill Rule:** If a subsequent bar touches both SL and TP, resolve pessimistically as **SL first** (unless TP1 was already hit on a strictly earlier bar).
  - Pre-v1.4 records lacking `lifecycleStatus` decode as `legacy-immediate-fill` and are excluded from the fixed v1.4 headline Win Rate (`CalibrationFilterConfig.headlineFixed`).
- **Automatic Signal Journal (`SignalJournalEngine`):**
  - 100% automatic tracking across 3 sections (`Strong Signals`, `Weak & Filtered`, `Trap Alerts`) with zero manual trade placement.
  - Applies the same causal fill-window, **fill-bar SL-only**, and pessimistic **same-bar SL-first** rules as `PassiveOutcomeEvaluator`, preserving the locked-WIN runner invariant after TP1.
- **Live Setup Validity, Execution Forensics, Portfolio Heat & Deterministic Narratives (`TradeValidityEvaluator`, `ExecutionForensicsAnalyzer`, `PortfolioHeatEstimator`, `SignalNarrativeBuilder`):**
  - `TradeValidityEvaluator` evaluates live execution readiness (including session-paused TradFi countdowns via `MarketHolidayCalendar.nextSessionOpen`) dynamically over immutable raw `TradeSignal.levels` and is strictly display/guidance-only (never mutates saved signals or enters calibration/stats).
  - `ExecutionForensicsAnalyzer` computes closed-trade MAE/MFE & 3-way loss stop-tightness diagnostics (Tight-Stop Whipsaws `0.5–1R`, Profit Givebacks `≥1R`, Immediate Adverse `<0.25R` via `StopTightnessCategory.immediateAdverseStop`); `PortfolioHeatEstimator` estimates correlated portfolio risk (`sqrt(wᵀ Σ w)`) for display/guidance only; `SignalNarrativeBuilder` generates deterministic plain-English explanations for Strong Signals, Trap Alerts, and Weak & Filtered rejections.
- **Score Honesty, Display-Only Calibration & Walk-Forward Replay (`ConfidenceCalibrator`, `WalkForwardReplayEngine`):**
  - Raw confluence scores (`0–100`) are labeled `Score` (not win probability) until `N >= 100` resolved filled trades activate walk-forward Platt scaling.
  - The `minimumConfidencePercent` gate ALWAYS evaluates the **RAW score**; calibrated probability is strictly display-only.
  - Every Win Rate displays sample size `n` and exact **Wilson 95% CI**, supplemented by Reliability Diagrams (`ReliabilityBinStat`), OOS drift telemetry (`CalibrationDriftReport`), `Regime × Killzone` heatmaps (`RegimeKillzoneCellStat`), and an interactive Walk-Forward Strategy Lab (`WalkForwardStrategyLabSheet`) reporting exposure-adjusted Sharpe/Sortino, `exposureFraction`, `expectancyTStat`, and `sampleConfidenceLabel`.
- **Plain-English Settings Copy (`SettingsCopy.swift`):**
  - All user-facing Settings labels, subtitles, enum display strings, and `(i)` popover help text live in `Confluence/UI/Settings/SettingsCopy.swift`. Never rename `Codable` keys or enum raw values when updating display copy.

## 4. Swift 6, Dependencies, Design System & Battery Discipline
- Enable Swift 6 strict concurrency (`SWIFT_STRICT_CONCURRENCY: complete`) and warnings-as-errors (`SWIFT_TREAT_WARNINGS_AS_ERRORS: YES`) on `SignalEngine`, `Confluence`, `ConfluenceTests`, and `ConfluenceUITests`.
- Pinned dependencies in `project.yml`:
  - `exyte/PopupView` from `5.0.9`.
  - Keychain storage uses native Swift 6 `Security.framework` (`KeychainStore`) — zero external dependency, no `unsafeFlags`.
  - Scan loading skeletons use native SwiftUI `NativeShimmerModifier` (honors `@Environment(\.accessibilityReduceMotion)` — zero third-party shimmer dependency).
  - Deleted packages/assets (`EmergeTools/Pow`, `DGCharts`, `CandleKit`, `LightweightCharts`, external `SwiftTradingView`, 3D SceneKit globe & textures) must NEVER be re-introduced (enforced by `verify_schema_and_ci_hygiene.py` and `build-ipa.yml`).
- **Unified iOS 27 `DesignTheme` (`Confluence/UI/Theme/DesignTokens.swift`):** Single visual system across 6 institutional presets × Light/Dark × OLED Pure Black × Okabe-Ito × `increaseContrast`, verified WCAG 2.1 AA (`>= 4.5:1`) across all 4,608 token pairs, with `LiquidGlassIntensity` wired to `liquidGlassControl(...)` (`accessibilityReduceTransparency` opaque fallback) and strict glass/content layer separation.
- **Battery & Resilience:** Foreground-only live price sockets (`LivePriceService` with OKX public WS/ticker failover behind Binance Vision, disconnecting on `scenePhase != .active`, max 8 symbols LRU), zero continuous idle animations (60s `TimelineView` on `SessionStatusStripView` and bar countdowns), `LazyVStack` on feeds, pure SwiftUI `Canvas` for Signal Card mini-charts (throttled <= 1 Hz) and native full-screen charts (Risk/Reward zone shading, 2-point Ruler, Killzone bands, Return-to-Setup bookmark, Replay Jump pills), `SwiftTradingViewAdapterView` and `TradingViewWebAdapterView` instantiated lazily ONLY on full-screen sheet with clean teardown, Backup v3 dry-run preview (`BackupRestorePreview`), and Smart Quiet-Hours Digest catch-up card (`NotificationInboxStore` / `NotificationInboxSheet`).
- **Audio:** Custom `.caf` files live at the root of `Confluence.app`. Use `AVAudioSession.Category.ambient` with `.mixWithOthers` so hardware mute switch is always respected.

## 5. Verification Checklist Before Shipping
1. `python3 scripts/verify_schema_and_ci_hygiene.py` passes 100% (Foundation-only `SignalEngine`, 1:1 parity across all 4 `Specs/schemas/*.json` files / 17 structs / 23 enums, `.caf` wiring, dead dependency/asset ban, zero `Info.plist` secrets).
2. `swift test --package-path Packages/SignalEngine --parallel -Xswiftc -warnings-as-errors` (with `CONFLUENCE_SCHEMA_FIXTURE_DIR` + post-test `verify_schema_and_ci_hygiene.py --fixtures-dir ... --require-fixtures`) passes 100%, covering full prefix-invariance causality, trap lifecycle, calendar/news edge cases, walk-forward replay net of fees/slippage, and OOS Brier/Platt calibration.
3. GitHub Actions `.github/workflows/build-ipa.yml` on `macos-latest` succeeds: `generate_sounds.py`, `generate_assets.py` (opaque RGB `color_type == 2` AppIcons), `xcodegen generate`, Simulator `xcodebuild test` (`ConfluenceTests` + `ConfluenceUITests` with `-parallel-testing-enabled NO`), Release `iphoneos` build (`CODE_SIGNING_ALLOWED=NO`), bundle asset/secret sanity checks, and unsigned `Confluence.ipa` artifact upload.
4. Never commit API keys or secrets.
