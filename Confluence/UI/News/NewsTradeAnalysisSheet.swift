import SwiftUI
import SignalEngine

public enum NewsAnalysisTarget: Identifiable, Hashable, Sendable {
    case event(EconomicEvent)
    case article(BreakingNewsItem)

    public var id: String {
        switch self {
        case .event(let ev): return "event-\(ev.id)"
        case .article(let item): return "article-\(item.id)"
        }
    }
}

private enum AINewsSummaryState: Equatable {
    case idle
    case loading
    case loaded(String)
    case unavailable(message: String, canRetry: Bool)
}

public struct NewsTradeAnalysisSheet: View {
    let target: NewsAnalysisTarget
    @Bindable var coordinator: MarketScannerCoordinator
    let onOpenChart: ((TradeSignal) -> Void)?

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedSymbol: String = ""
    @State private var evaluation: NewsTradeEvaluation?
    @State private var isEvaluating: Bool = false
    @State private var evaluationTask: Task<Void, Never>?
    @State private var aiSummaryTask: Task<Void, Never>?
    @State private var aiSummaryState: AINewsSummaryState = .idle

    public init(
        target: NewsAnalysisTarget,
        coordinator: MarketScannerCoordinator,
        onOpenChart: ((TradeSignal) -> Void)? = nil
    ) {
        self.target = target
        self.coordinator = coordinator
        self.onOpenChart = onOpenChart
    }

    private var summary: NewsMarketSummary {
        switch target {
        case .event(let ev):
            return NewsTradeAnalyzer.summarize(
                event: ev,
                nowEpochSeconds: Date().timeIntervalSince1970,
                whipsawWindowMinutes: coordinator.settings.buildEngineConfig().postNewsWhipsawMinutesAfter
            )
        case .article(let item):
            return NewsTradeAnalyzer.summarize(newsItem: item)
        }
    }

    private var candidateSymbols: [String] {
        let fromSummary = summary.assetImpacts.map(\.symbol)
        return fromSummary.isEmpty ? ["BTC/USDT", "XAU/USD", "EUR/USD", "US500", "NAS100"] : fromSummary
    }

    private var levelGridColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)]
        }
        return [
            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)
        ]
    }

    private func validatedHTTPURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else { return nil }
        return url
    }

    private func formattedRecapTimestamp(_ s: NewsMarketSummary) -> String {
        let use24 = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone
        if case let .event(ev) = target, !ev.isExactClock {
            let dateLabel = TimeDisplayFormatter.formatDate(ev.scheduledEpochSeconds, useUTCTimeZone: useUTC)
            return "\(dateLabel) · \(ev.timeMode.rawValue.uppercased())"
        }
        return TimeDisplayFormatter.formatDateTime(
            epochSeconds: s.timestampEpochSeconds,
            use24Hour: use24,
            useUTC: useUTC
        )
    }

    public var body: some View {
        let currentSummary = summary
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    // 1. News / Event Recap Card
                    recapSection(currentSummary)

                    // Optional AI Second-Opinion note (concurrent, explicit loading/error/quota state; never overrides deterministic levels)
                    if coordinator.settings.payload.geminiEnabled {
                        aiSummarySection(currentSummary)
                    }

                    // 2. Expected Market Direction & Why It Moves Markets
                    directionSection(currentSummary)

                    // 3. Interactive News + Math Trade Setup Generator
                    tradeGeneratorSection(currentSummary)
                }
                .padding(DesignTokens.Spacing.md)
                .padding(.bottom, DesignTokens.Spacing.lg)
            }
            .themedCanvasBackground()
            .navigationTitle("News & Trade Analysis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(DesignTokens.Typography.sectionTitle)
                }
            }
            .task {
                if selectedSymbol.isEmpty, let first = candidateSymbols.first {
                    selectedSymbol = first
                    startEvaluation(summary: currentSummary, symbol: first)
                }
                if coordinator.settings.payload.geminiEnabled && aiSummaryState == .idle {
                    startAISummary(summary: currentSummary, symbols: candidateSymbols)
                }
            }
            .onDisappear {
                evaluationTask?.cancel()
                evaluationTask = nil
                aiSummaryTask?.cancel()
                aiSummaryTask = nil
            }
        }
    }

    // MARK: - Optional AI Second Opinion (Concurrent, Honest States)

    @ViewBuilder
    private func aiSummarySection(_ s: NewsMarketSummary) -> some View {
        switch aiSummaryState {
        case .idle:
            EmptyView()
        case .loading:
            HStack(spacing: DesignTokens.Spacing.sm) {
                ProgressView().controlSize(.small)
                Text("Generating AI second opinion (\(coordinator.settings.payload.aiProvider.shortLabel))...")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface()
        case .loaded(let aiNote):
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Label("AI Second Opinion (\(coordinator.settings.payload.aiProvider.shortLabel))", systemImage: "sparkles")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.accent)
                Text(aiNote)
                    .font(DesignTokens.Typography.body)
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface()
            .accessibilityElement(children: .combine)
        case .unavailable(let message, let canRetry):
            HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(DesignTokens.Typography.body)
                    .foregroundStyle(theme.warning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("AI Second Opinion Unavailable")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text(message)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DesignTokens.Spacing.xs)
                if canRetry {
                    Button("Retry") {
                        startAISummary(summary: s, symbols: candidateSymbols)
                    }
                    .font(DesignTokens.Typography.secondary.weight(.bold))
                    .foregroundStyle(theme.accent)
                    .compactPillChrome(fill: theme.accentSubtle, horizontalPadding: DesignTokens.Spacing.sm)
                    .buttonStyle(.plain)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface()
        }
    }

    // MARK: - Section 1: Recap

    private func recapSection(_ s: NewsMarketSummary) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                pill(s.severity.rawValue.uppercased(), color: severityColor(s.severity))
                pill(s.headlineBias.rawValue, color: biasColor(s.headlineBias))
                Spacer()
                Text(formattedRecapTimestamp(s))
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }

            Text(s.title)
                .font(theme.heroTitleFont)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Source: \(s.source)")
                .font(DesignTokens.Typography.caption.weight(.medium))
                .foregroundStyle(theme.textSecondary)

            Text(s.recap)
                .font(DesignTokens.Typography.body)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if case let .event(ev) = target {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    macroValueBox(
                        "ACTUAL",
                        formatEventNumber(ev.actual, unit: ev.unit, multiplier: ev.multiplier),
                        accent: ev.isPublished ? theme.textPrimary : theme.textTertiary
                    )
                    macroValueBox(
                        "FORECAST",
                        formatEventNumber(ev.forecast, unit: ev.unit, multiplier: ev.multiplier),
                        accent: theme.textSecondary
                    )
                    macroValueBox(
                        "PREVIOUS",
                        formatEventNumber(ev.revisedPrevious ?? ev.previous, unit: ev.unit, multiplier: ev.multiplier),
                        accent: theme.textTertiary
                    )
                }
            }

            if let safeURL = validatedHTTPURL(s.url) {
                Link(destination: safeURL) {
                    Label("Open Source Article", systemImage: "safari")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.neutralAccent)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface()
    }

    // MARK: - Section 2: Expected Market Direction

    private func directionSection(_ s: NewsMarketSummary) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Label("Expected Market Direction", systemImage: "arrow.up.right.and.arrow.down.left")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            if !s.whyItMovesMarket.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("WHY THIS MOVES THE MARKET")
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(theme.textTertiary)
                    ForEach(s.whyItMovesMarket, id: \.self) { bullet in
                        HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                            Text("•")
                                .font(DesignTokens.Typography.secondary.weight(.bold))
                                .foregroundStyle(theme.accent)
                                .accessibilityHidden(true)
                            Text(bullet)
                                .font(DesignTokens.Typography.secondary)
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(DesignTokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
            }

            ForEach(s.assetImpacts) { impact in
                HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text(impact.symbol)
                                .font(DesignTokens.Typography.primaryLabel)
                                .foregroundStyle(theme.textPrimary)
                            Text(impact.displayName)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textTertiary)
                        }
                        Text(impact.rationale)
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    pill(impact.direction.rawValue, color: biasColor(impact.direction))
                }
                .padding(DesignTokens.Spacing.sm)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface()
    }

    // MARK: - Section 3: Interactive News + Math Trade Generator

    private func tradeGeneratorSection(_ s: NewsMarketSummary) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack {
                Label("News + Math Trade Setup", systemImage: "scope")
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text(coordinator.settings.payload.entryTimeframe.displayLabel)
                    .font(DesignTokens.Typography.compactValue.weight(.bold))
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(theme.accentSubtle, in: Capsule())
            }

            Text("Select an impacted pair to run closed-candle ICT, Trend, Trap, Regime & Risk math against this catalyst:")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(candidateSymbols, id: \.self) { sym in
                        let isSelected = (selectedSymbol == sym)
                        Button {
                            selectedSymbol = sym
                            startEvaluation(summary: s, symbol: sym)
                        } label: {
                            Text(sym)
                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                                .foregroundStyle(isSelected ? theme.onAccent : theme.textPrimary)
                                .compactPillChrome(
                                    fill: isSelected ? theme.accent : theme.surfaceElevated,
                                    horizontalPadding: DesignTokens.Spacing.md
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }

            if isEvaluating {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Evaluating live closed candles & confluence for \(selectedSymbol)...")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DesignTokens.Spacing.md)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
            } else if let eval = evaluation {
                evaluationResultCard(eval)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface()
    }

    @ViewBuilder
    private func evaluationResultCard(_ eval: NewsTradeEvaluation) -> some View {
        let isActionable = (eval.verdict == .actionableSetup)
        let verdictColor = isActionable ? theme.positive : theme.warning

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Label(
                    eval.verdict.rawValue,
                    systemImage: isActionable ? "checkmark.seal.fill" : "hand.raised.fill"
                )
                .font(DesignTokens.Typography.primaryLabel)
                .foregroundStyle(verdictColor)
                Spacer()
                pill("News: \(eval.newsBias.rawValue)", color: biasColor(eval.newsBias))
            }

            Text(eval.headlineSummary)
                .font(DesignTokens.Typography.primaryLabel)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if let sig = eval.signal,
               let lv = coordinator.settings.displayLevels(for: sig) ?? sig.levels {
                let activeOffset = coordinator.settings.payload.showBrokerAdjustedLevels
                    ? coordinator.settings.brokerOffset(for: sig.symbol)
                    : nil
                let dec = PriceFormatHelper.decimals(for: sig.symbol, marketClass: sig.marketClass, referencePrice: lv.entryMid)

                if let activeOffset {
                    let isStale = activeOffset.isStale()
                    Label(
                        isStale ? "Broker Offset Active (Stale >24h)" : "Broker-Matched Display Levels",
                        systemImage: isStale ? "clock.badge.exclamationmark" : "arrow.left.arrow.right"
                    )
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(isStale ? theme.warning : theme.neutralAccent)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background((isStale ? theme.warning : theme.neutralAccent).opacity(0.14), in: Capsule())
                }

                LazyVGrid(columns: levelGridColumns, spacing: DesignTokens.Spacing.xs) {
                    levelBox(
                        "DIRECTION",
                        sig.direction.rawValue.uppercased(),
                        sub: "\(WinRateBadgeView.rawScoreLabel(sig.confidencePercent)) · \(sig.strengthBreakdown?.strengthLabel ?? sig.tier.displayName)",
                        accent: theme.color(for: sig.direction)
                    )
                    levelBox(
                        "R:R RATIO",
                        "1:\(String(format: "%.2f", lv.riskRewardRatio))",
                        sub: lv.isTP2Enabled ? "Target 2 1:\(String(format: "%.1f", lv.tp2RiskRewardRatio))" : "Target 1 Only",
                        accent: theme.textPrimary
                    )
                    levelBox(
                        "ENTRY ZONE",
                        "\(PriceFormatHelper.format(lv.entryLow, decimals: dec))\nto \(PriceFormatHelper.format(lv.entryHigh, decimals: dec))",
                        sub: "Mid \(PriceFormatHelper.format(lv.entryMid, decimals: dec))",
                        accent: theme.accent
                    )
                    levelBox(
                        "STOP LOSS",
                        PriceFormatHelper.format(lv.stopLoss, decimals: dec),
                        sub: "-\(String(format: "%.2f", lv.riskPercent))% Risk",
                        accent: theme.negative
                    )
                    levelBox(
                        "TARGET 1",
                        PriceFormatHelper.format(lv.tp1, decimals: dec),
                        sub: "+\(String(format: "%.2f", lv.reward1Percent))%",
                        accent: theme.positive
                    )
                    levelBox(
                        "TARGET 2",
                        lv.isTP2Enabled ? PriceFormatHelper.format(lv.tp2, decimals: dec) : "Disabled",
                        sub: lv.isTP2Enabled ? "+\(String(format: "%.2f", lv.reward2Percent))%" : "Signal Rules & AI",
                        accent: lv.isTP2Enabled ? theme.positive : theme.textTertiary
                    )
                }
            }

            if !eval.alignmentNotes.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("TECHNICAL & NEWS ALIGNMENT")
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(theme.textTertiary)
                    ForEach(eval.alignmentNotes, id: \.self) { note in
                        Text("• \(note)")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !eval.requiredConfirmations.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("CONFIRMATIONS REQUIRED BEFORE TRADING")
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(theme.warning)
                    ForEach(eval.requiredConfirmations, id: \.self) { req in
                        Text("• \(req)")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(DesignTokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
            }

            if let sig = eval.signal, let openChart = onOpenChart {
                Button {
                    openChart(sig)
                    dismiss()
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Image(systemName: "chart.xyaxis.line")
                            .accessibilityHidden(true)
                        Text(isActionable ? "Open Interactive Chart Setup" : "Inspect Live Chart Structure")
                            .font(DesignTokens.Typography.primaryLabel)
                    }
                    .foregroundStyle(isActionable ? theme.onAccent : theme.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .background(
                        isActionable ? theme.accent : theme.surface,
                        in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                            .strokeBorder(isActionable ? Color.clear : theme.hairline, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                .strokeBorder(verdictColor.opacity(0.45), lineWidth: 1)
        )
    }

    // MARK: - Concurrent Tasks (Cancellable)

    private func startEvaluation(summary: NewsMarketSummary, symbol: String) {
        evaluationTask?.cancel()
        isEvaluating = true
        evaluationTask = Task { @MainActor in
            let result = await coordinator.evaluateNewsTrade(summary: summary, symbol: symbol)
            guard !Task.isCancelled, selectedSymbol == symbol else { return }
            self.evaluation = result
            self.isEvaluating = false
        }
    }

    private func startAISummary(summary: NewsMarketSummary, symbols: [String]) {
        aiSummaryTask?.cancel()
        aiSummaryState = .loading
        let headline = summary.title
        aiSummaryTask = Task { @MainActor in
            let provider = coordinator.settings.payload.aiProvider
            let hasKey = await KeychainStore.shared.hasValue(for: provider.keychainKey)
            guard !Task.isCancelled else { return }
            if !hasKey {
                aiSummaryState = .unavailable(
                    message: "Add a \(provider.shortLabel) API key in Signal Rules & AI to enable AI news reviews. Deterministic analysis remains active.",
                    canRetry: false
                )
                return
            }

            let limit = coordinator.settings.payload.geminiDailyCallLimit
            let usedBefore = AIDailyUsageTracker.currentCount()
            coordinator.geminiDailyCallsUsed = usedBefore
            if usedBefore >= limit {
                aiSummaryState = .unavailable(
                    message: "Shared daily AI cap reached (\(usedBefore)/\(limit)). Deterministic analysis remains active.",
                    canRetry: false
                )
                return
            }

            let note = await coordinator.summarizeBreakingNewsImpact(
                headline: headline,
                affectedAssets: symbols
            )
            guard !Task.isCancelled else { return }

            if let note, !note.isEmpty {
                aiSummaryState = .loaded(note)
            } else {
                let usedAfter = AIDailyUsageTracker.currentCount()
                coordinator.geminiDailyCallsUsed = usedAfter
                if usedAfter >= limit {
                    aiSummaryState = .unavailable(
                        message: "Shared daily AI cap reached (\(usedAfter)/\(limit)). Deterministic analysis remains active.",
                        canRetry: false
                    )
                } else {
                    aiSummaryState = .unavailable(
                        message: "\(provider.shortLabel) could not return a review right now. Deterministic analysis remains active.",
                        canRetry: true
                    )
                }
            }
        }
    }

    // MARK: - Styling Helpers

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(DesignTokens.Typography.caption.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func macroValueBox(_ title: String, _ value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DesignTokens.Typography.caption.weight(.bold))
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(DesignTokens.Typography.primaryValue)
                .foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Spacing.xs)
        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func levelBox(_ title: String, _ value: String, sub: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DesignTokens.Typography.caption.weight(.bold))
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(DesignTokens.Typography.primaryValue)
                .foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
            Text(sub)
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(DesignTokens.Spacing.xs)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func severityColor(_ sev: NewsCatalystSeverity) -> Color {
        switch sev {
        case .high: return theme.negative
        case .medium: return theme.warning
        case .low: return theme.textSecondary
        }
    }

    private func biasColor(_ bias: NewsDirectionBias) -> Color {
        switch bias {
        case .bullish: return theme.positive
        case .bearish: return theme.negative
        case .twoWayWhipsaw: return theme.warning
        case .neutral: return theme.textSecondary
        }
    }

    private func formatEventNumber(_ val: Double?, unit: String?, multiplier: String?) -> String {
        guard let val else { return "—" }
        let suffix: String
        switch multiplier?.lowercased() {
        case "thousands": suffix = "K"
        case "millions": suffix = "M"
        case "billions": suffix = "B"
        default: suffix = (unit?.lowercased() == "percent") ? "%" : ""
        }
        if abs(val) >= 1000 {
            return String(format: "%.0f%@", val, suffix)
        }
        return String(format: "%.2f%@", val, suffix)
    }
}
