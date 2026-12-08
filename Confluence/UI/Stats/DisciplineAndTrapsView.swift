import SwiftUI
import SignalEngine

/// Dedicated Discipline, Psychology Coach & Active Behavioral Traps surface.
/// Surfaces `traderPsychologyReport`, `profileWinRateComparison`, and live/recent `trapLogs`
/// with zero mock data and clean iPhone-12 density.
public struct DisciplineAndTrapsView: View {
    @Bindable public var coordinator: MarketScannerCoordinator
    public let palette: ConfluencePalette

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var activeTraps: [TrapLogSnapshot] {
        coordinator.trapLogs.filter { $0.currentState != .invalid }
    }

    private var recentInvalidTraps: [TrapLogSnapshot] {
        Array(coordinator.trapLogs.filter { $0.currentState == .invalid }.prefix(6))
    }

    public var body: some View {
        let report = coordinator.traderPsychologyReport
        let profileComp = coordinator.profileWinRateComparison
        let ruleScorecard = RuleCostScorecard.build(from: coordinator.journalCoordinator.allEntries)
        let use24h = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone

        ScrollView {
            VStack(spacing: 14) {
                // 1. Discipline Score & Behavioral Coach Card
                disciplineCoachCard(report: report)

                // 2. Active Strategy Profile vs Overall Comparison
                profileComparisonCard(comparison: profileComp)

                // 3. Rule-Cost Shadow Lab (proves whether each filter saves or costs R)
                ruleCostShadowLabCard(scorecard: ruleScorecard)

                // 4. Active Behavioral Traps Monitor
                activeTrapsCard(use24h: use24h, useUTC: useUTC)
            }
            .padding(14)
        }
        .contentMargins(.bottom, 108, for: .scrollContent)
        .background(ObsidianSovereignBackdropView(palette: palette))
    }

    private func disciplineCoachCard(report: TraderPsychologyCoachReport) -> some View {
        let scoreTone: Color = {
            if report.disciplineScorePercent >= 80 { return palette.longEmerald }
            if report.disciplineScorePercent >= 60 { return palette.champagneGold }
            return palette.shortCrimson
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("TRADER DISCIPLINE COACH")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.secondaryInk)
                    Text("Audited strictly on Strong Signals · \(report.enabledCoreCount) active core rules")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(report.disciplineScorePercent.rounded()))%")
                        .font(.title3.weight(.heavy).monospacedDigit())
                        .foregroundStyle(scoreTone)
                    Text(report.filterHoppingDetected ? "Filter-Hopping" : "Steady")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(report.filterHoppingDetected ? palette.trapAmber : palette.longEmerald)
                }
            }

            if report.insights.isEmpty {
                Text("Run live scans and let Strong Signals resolve to unlock personalized filter-hopping, cadence, and Order Flow discipline coaching.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            } else {
                ForEach(report.insights) { insight in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: iconName(for: insight.severity))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(iconColor(for: insight.severity))
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(insight.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(palette.primaryInk)
                            Text(insight.detail)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(14)
        .institutionalCard(palette: palette)
    }

    private func profileComparisonCard(comparison: ProfileWinRateComparison) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ACTIVE PROFILE VS. OVERALL")
                .font(.caption.weight(.bold))
                .foregroundStyle(palette.secondaryInk)

            HStack(spacing: 10) {
                profileStatColumn(title: "CURRENT PROFILE", stat: comparison.activeProfile)
                Divider().overlay(palette.border.opacity(0.5))
                profileStatColumn(title: "ALL PROFILES", stat: comparison.overall)
            }
        }
        .padding(14)
        .institutionalCard(palette: palette)
    }

    private func profileStatColumn(title: String, stat: WinRateSliceStat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(palette.tertiaryInk)
            if stat.totalResolved > 0 {
                Text(String(format: "%.1f%%", stat.winRate * 100.0))
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(stat.winRate >= 0.5 ? palette.longEmerald : palette.shortCrimson)
                Text("\(stat.wins)W / \(stat.losses)L · n=\(stat.totalResolved)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                Text(String(format: "Avg %+.2fR", stat.averageR))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(stat.averageR >= 0 ? palette.longEmerald : palette.shortCrimson)
                if let ci = stat.winRateCI {
                    Text("95% CI \(ci.percentRangeLabel)")
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(palette.tertiaryInk)
                }
            } else {
                Text("—")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(palette.tertiaryInk)
                Text("No resolved trades yet")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ruleCostShadowLabCard(scorecard: RuleCostScorecard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("RULE-COST SHADOW LAB")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.secondaryInk)
                    Text("Shadow-tracks blocked setups to prove which filters save vs. cost R")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }
                Spacer()
                if scorecard.totalShadowEvaluated > 0 {
                    Text(String(format: "%+.2fR", scorecard.totalNetRSaved))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(scorecard.totalNetRSaved >= 0 ? palette.longEmerald : palette.shortCrimson)
                }
            }

            if scorecard.rows.isEmpty {
                Text("No filtered setups have resolved yet. Confluence automatically tracks Weak & Filtered setups in the background to grade every rule honestly.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            } else {
                ForEach(scorecard.rows.prefix(8)) { row in
                    let tone: Color = {
                        if row.blockedResolved < 5 { return palette.secondaryInk }
                        if row.netRSaved >= 0.5 { return palette.longEmerald }
                        if row.netRSaved <= -0.5 { return palette.shortCrimson }
                        return palette.champagneGold
                    }()
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.rule.displayName)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(palette.primaryInk)
                            Text("Blocked \(row.blockedTotal) · \(row.blockedLosers)L / \(row.blockedWinners)W resolved")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(row.blockedResolved > 0 ? String(format: "%+.2fR", row.netRSaved) : "—")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(tone)
                            Text(row.verdictLabel)
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(tone)
                        }
                    }
                    .padding(9)
                    .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(14)
        .institutionalCard(palette: palette)
    }

    private func activeTrapsCard(use24h: Bool, useUTC: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("BEHAVIORAL TRAP MONITOR")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text("\(activeTraps.count) active")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(activeTraps.isEmpty ? palette.tertiaryInk : palette.trapAmber)
            }

            if activeTraps.isEmpty && recentInvalidTraps.isEmpty {
                Text("No active or recent Bull/Bear Traps logged yet. Traps appear automatically when scans detect liquidity sweeps or failed breakouts.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            } else {
                if !activeTraps.isEmpty {
                    ForEach(activeTraps.prefix(12)) { trap in
                        trapRow(trap, use24h: use24h, useUTC: useUTC)
                    }
                }
                if !recentInvalidTraps.isEmpty {
                    Text("RECENTLY INVALIDATED")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(palette.tertiaryInk)
                        .padding(.top, 4)
                    ForEach(recentInvalidTraps) { trap in
                        trapRow(trap, use24h: use24h, useUTC: useUTC)
                            .opacity(0.75)
                    }
                }
            }
        }
        .padding(14)
        .institutionalCard(palette: palette)
    }

    private func trapRow(_ trap: TrapLogSnapshot, use24h: Bool, useUTC: Bool) -> some View {
        let isBullTrap = trap.direction == .bullTrap
        let accent = isBullTrap ? palette.shortCrimson : palette.longEmerald
        let prec = ChartPricePrecision.resolve(
            symbol: trap.symbol,
            marketClass: WatchlistDefaults.descriptor(for: trap.symbol)?.marketClass ?? .crypto,
            referencePrice: trap.priceLevel
        )

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(trap.symbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.primaryInk)
                Text(trap.timeframe.displayLabel)
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(palette.surface, in: Capsule())
                Text(trap.direction.rawValue)
                    .font(.system(size: 9.5, weight: .heavy))
                    .foregroundStyle(accent)
                Spacer()
                Text(trap.currentState.rawValue.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(trap.currentState == .invalid ? palette.tertiaryInk : palette.trapAmber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((trap.currentState == .invalid ? palette.surface : palette.trapAmber.opacity(0.16)), in: Capsule())
            }

            HStack(spacing: 8) {
                Text("Level \(prec.format(trap.priceLevel))")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.champagneGold)
                Text("· \(trap.triggerKind.rawValue)")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                Spacer()
                Text(TimeDisplayFormatter.formatShortTime(epochSeconds: trap.triggeredAt.timeIntervalSince1970, use24Hour: use24h, useUTC: useUTC))
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
        .padding(9)
        .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func iconName(for severity: TraderPsychologyInsight.Severity) -> String {
        switch severity {
        case .positive: return "checkmark.shield.fill"
        case .neutral: return "info.circle.fill"
        case .caution: return "exclamationmark.triangle.fill"
        }
    }

    private func iconColor(for severity: TraderPsychologyInsight.Severity) -> Color {
        switch severity {
        case .positive: return palette.longEmerald
        case .neutral: return palette.champagneGold
        case .caution: return palette.trapAmber
        }
    }
}
