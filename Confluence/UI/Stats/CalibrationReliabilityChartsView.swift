import SwiftUI
import SignalEngine

/// iOS 27 Content-Layer calibration telemetry suite rendered inside `StatsCalibrationTabView`:
/// 1. Out-of-Sample Calibration Skill Card (`OOS Brier`, `BSS`, `ECE`, and rolling drift alert).
/// 2. Pure SwiftUI `Canvas` Reliability Diagram with exact Wilson 95% CI error bars.
/// 3. Interactive `MarketRegime × KillzoneSession` Performance Heatmap.
public struct CalibrationReliabilityChartsView: View {
    public let calibrator: ConfidenceCalibrator
    public let reliabilityBins: [ReliabilityBinStat]
    public let driftReport: CalibrationDriftReport?
    public let heatmapCells: [RegimeKillzoneCellStat]

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedHeatmapCell: RegimeKillzoneCellStat? = nil

    public init(
        calibrator: ConfidenceCalibrator,
        reliabilityBins: [ReliabilityBinStat],
        driftReport: CalibrationDriftReport?,
        heatmapCells: [RegimeKillzoneCellStat]
    ) {
        self.calibrator = calibrator
        self.reliabilityBins = reliabilityBins
        self.driftReport = driftReport
        self.heatmapCells = heatmapCells
    }

    private var populatedBins: [ReliabilityBinStat] {
        reliabilityBins.filter { $0.sampleCount > 0 }
    }

    private var activeRegimes: [MarketRegime] {
        MarketRegime.allCases.filter { regime in
            heatmapCells.contains { $0.regime == regime && $0.totalResolved > 0 }
        }
    }

    private var activeKillzones: [KillzoneSession] {
        KillzoneSession.allCases.filter { kz in
            heatmapCells.contains { $0.killzone == kz && $0.totalResolved > 0 }
        }
    }

    private var heatmapLookup: [String: RegimeKillzoneCellStat] {
        Dictionary(
            heatmapCells.map { ("\($0.regime.rawValue)|\($0.killzone.rawValue)", $0) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    public var body: some View {
        VStack(spacing: DesignTokens.Spacing.md) {
            oosSkillAndDriftCard
            reliabilityDiagramCard
            regimeKillzoneHeatmapCard
        }
    }

    // MARK: - 1. OOS Skill & Calibration Drift Card

    private var oosSkillAndDriftCard: some View {
        let brierText = calibrator.oosBrierScore.map { String(format: "%.3f", $0) } ?? "—"
        let bssText = calibrator.brierSkillScore.map { String(format: "%+.3f", $0) } ?? "—"
        let eceText = calibrator.expectedCalibrationError.map { String(format: "%.1f%%", $0 * 100.0) } ?? "—"

        let bssColor: Color = {
            guard let bss = calibrator.brierSkillScore else { return theme.textSecondary }
            if bss > 0.02 { return theme.positive }
            if bss >= -0.02 { return theme.warning }
            return theme.negative
        }()

        let eceColor: Color = {
            guard let ece = calibrator.expectedCalibrationError else { return theme.textSecondary }
            if ece <= 0.05 { return theme.positive }
            if ece <= 0.10 { return theme.warning }
            return theme.negative
        }()

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OOS Calibration Skill")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text(
                        calibrator.isActive
                            ? "Expanding-window walk-forward Platt check (OOS n=\(calibrator.oosSampleCount ?? 0))"
                            : "Activates at \(ConfidenceCalibrator.minimumSamples) resolved filled trades (\(calibrator.sampleCount)/\(ConfidenceCalibrator.minimumSamples))"
                    )
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: DesignTokens.Spacing.xs)

                Label(
                    calibrator.isActive ? "Active" : "Warming Up",
                    systemImage: calibrator.isActive ? "checkmark.seal.fill" : "hourglass"
                )
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(calibrator.isActive ? theme.positive : theme.textSecondary)
                .padding(.horizontal, DesignTokens.Spacing.xs)
                .padding(.vertical, DesignTokens.Spacing.xxs)
                .background(
                    (calibrator.isActive ? theme.positive : theme.textSecondary).opacity(0.14),
                    in: Capsule()
                )
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    skillMetricCell(title: "OOS Brier", value: brierText, subtitle: "Lower is better", tint: theme.accent)
                    skillMetricCell(title: "Brier Skill (BSS)", value: bssText, subtitle: "> 0 beats base rate", tint: bssColor)
                    skillMetricCell(title: "Expected Error (ECE)", value: eceText, subtitle: "Mean bin gap", tint: eceColor)
                }
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    skillMetricCell(title: "OOS Brier", value: brierText, subtitle: "Lower = better", tint: theme.accent)
                    skillMetricCell(title: "Brier Skill", value: bssText, subtitle: "> 0 = edge", tint: bssColor)
                    skillMetricCell(title: "ECE", value: eceText, subtitle: "Mean gap", tint: eceColor)
                }
            }

            if let drift = driftReport, drift.recentSampleCount > 0 {
                let driftColor = drift.isDrifting ? theme.warning : theme.positive
                let driftIcon = drift.isDrifting ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Label(drift.statusLabel, systemImage: driftIcon)
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .foregroundStyle(driftColor)
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        Text(String(format: "ΔWR %+.1fpp · ΔBrier %+.3f", drift.winRateDelta * 100.0, drift.brierDelta))
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                    }
                    Text(drift.summaryText)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DesignTokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    driftColor.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        .strokeBorder(driftColor.opacity(0.32), lineWidth: 0.75)
                )
                .accessibilityElement(children: .combine)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func skillMetricCell(
        title: String,
        value: String,
        subtitle: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(DesignTokens.Typography.primaryValue)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - 2. Reliability Diagram (Pure SwiftUI Canvas + Wilson 95% CI Error Bars)

    private var reliabilityDiagramCard: some View {
        let bins = populatedBins

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reliability Diagram")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Text("Predicted probability vs. empirical closed-bar win rate (95% Wilson CI whiskers)")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if bins.isEmpty {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "chart.dots.scatter")
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityHidden(true)
                    Text("No resolved filled trades yet — reliability bins populate automatically as setups close.")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, DesignTokens.Spacing.xs)
            } else {
                Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                    drawReliabilityCanvas(context: &context, size: size, bins: bins)
                }
                .frame(height: 192)
                .background(
                    theme.surfaceElevated.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(reliabilityAccessibilitySummary(bins: bins))

                // Per-bin exact Wilson 95% CI + sample count rows
                VStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(bins) { bin in
                        let gapColor = binGapColor(bin.calibrationGap)
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text(bin.label)
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .frame(minWidth: 54, alignment: .leading)

                            Text(String(format: "Pred %.0f%%", bin.meanPredictedProbability * 100.0))
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)

                            Spacer(minLength: DesignTokens.Spacing.xxs)

                            WinRateBadgeView(
                                wins: bin.wins,
                                totalResolved: bin.sampleCount,
                                compact: true
                            )

                            Text(String(format: "%+.0fpp", bin.calibrationGap * 100.0))
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(gapColor)
                                .frame(minWidth: 42, alignment: .trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func binGapColor(_ gap: Double) -> Color {
        let mag = abs(gap)
        if mag <= 0.08 { return theme.positive }
        if mag <= 0.16 { return theme.warning }
        return theme.negative
    }

    private func drawReliabilityCanvas(
        context: inout GraphicsContext,
        size: CGSize,
        bins: [ReliabilityBinStat]
    ) {
        let leftPad: CGFloat = 34
        let rightPad: CGFloat = 14
        let topPad: CGFloat = 14
        let bottomPad: CGFloat = 24
        let plotW = max(20, size.width - leftPad - rightPad)
        let plotH = max(20, size.height - topPad - bottomPad)

        func pt(x: Double, y: Double) -> CGPoint {
            let cx = leftPad + CGFloat(min(1.0, max(0.0, x))) * plotW
            let cy = topPad + (1.0 - CGFloat(min(1.0, max(0.0, y)))) * plotH
            return CGPoint(x: cx, y: cy)
        }

        // Gridlines & axis ticks
        let gridColor = theme.chart.grid.color
        let axisColor = theme.textTertiary
        for frac in [0.0, 0.25, 0.50, 0.75, 1.0] {
            let yPos = pt(x: 0, y: frac).y
            var hLine = Path()
            hLine.move(to: CGPoint(x: leftPad, y: yPos))
            hLine.addLine(to: CGPoint(x: leftPad + plotW, y: yPos))
            context.stroke(hLine, with: .color(gridColor), lineWidth: 0.5)

            if frac == 0.0 || frac == 0.5 || frac == 1.0 {
                let yLbl = Text("\(Int(frac * 100))%")
                    .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(axisColor)
                context.draw(yLbl, at: CGPoint(x: leftPad - 5, y: yPos), anchor: .trailing)

                let xPos = pt(x: frac, y: 0).x
                let xLbl = Text("\(Int(frac * 100))%")
                    .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(axisColor)
                context.draw(xLbl, at: CGPoint(x: xPos, y: topPad + plotH + 11), anchor: .center)
            }
        }

        // Perfect calibration diagonal y = x
        var diag = Path()
        diag.move(to: pt(x: 0, y: 0))
        diag.addLine(to: pt(x: 1, y: 1))
        context.stroke(
            diag,
            with: .color(theme.textTertiary.opacity(0.65)),
            style: StrokeStyle(lineWidth: 1.0, dash: [4, 4])
        )

        // Connect empirical bin centers
        let sorted = bins.sorted { $0.meanPredictedProbability < $1.meanPredictedProbability }
        if sorted.count >= 2 {
            var curve = Path()
            for (idx, bin) in sorted.enumerated() {
                let p = pt(x: bin.meanPredictedProbability, y: bin.empiricalWinRate)
                if idx == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
            }
            context.stroke(curve, with: .color(theme.accent.opacity(0.8)), lineWidth: 1.4)
        }

        // Wilson 95% CI whiskers + sample-scaled calibration dots
        for bin in sorted {
            let center = pt(x: bin.meanPredictedProbability, y: bin.empiricalWinRate)
            if let ci = bin.winRateCI {
                let loPt = pt(x: bin.meanPredictedProbability, y: ci.lower)
                let hiPt = pt(x: bin.meanPredictedProbability, y: ci.upper)
                var whisker = Path()
                whisker.move(to: loPt)
                whisker.addLine(to: hiPt)
                whisker.move(to: CGPoint(x: loPt.x - 3.5, y: loPt.y))
                whisker.addLine(to: CGPoint(x: loPt.x + 3.5, y: loPt.y))
                whisker.move(to: CGPoint(x: hiPt.x - 3.5, y: hiPt.y))
                whisker.addLine(to: CGPoint(x: hiPt.x + 3.5, y: hiPt.y))
                context.stroke(whisker, with: .color(theme.accent.opacity(0.7)), lineWidth: 1.1)
            }

            let radius = CGFloat(min(7.5, max(3.5, 2.8 + sqrt(Double(bin.sampleCount)) * 0.7)))
            let dotRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let dotColor = binGapColor(bin.calibrationGap)
            context.fill(Path(ellipseIn: dotRect), with: .color(dotColor))
            context.stroke(Path(ellipseIn: dotRect), with: .color(theme.surface), lineWidth: 1.2)
        }
    }

    private func reliabilityAccessibilitySummary(bins: [ReliabilityBinStat]) -> String {
        let details = bins.map { bin in
            "\(bin.label): predicted \(Int((bin.meanPredictedProbability * 100).rounded())) percent, actual \(Int((bin.empiricalWinRate * 100).rounded())) percent across \(bin.sampleCount) trades"
        }.joined(separator: "; ")
        return "Calibration reliability diagram. \(details)."
    }

    // MARK: - 3. Regime x Killzone Performance Heatmap

    private var regimeKillzoneHeatmapCard: some View {
        let regimes = activeRegimes
        let killzones = activeKillzones
        let lookup = heatmapLookup

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Regime × Killzone Heatmap")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Text("Tap any cell to inspect sample size n, Wilson 95% CI, and average R")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if regimes.isEmpty || killzones.isEmpty {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "square.grid.3x3")
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityHidden(true)
                    Text("No regime × killzone trade combinations recorded yet.")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, DesignTokens.Spacing.xs)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        // Column Header Row
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text("Regime")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.textTertiary)
                                .frame(width: 82, alignment: .leading)
                            ForEach(killzones, id: \.self) { kz in
                                Text(kz.displayName)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(width: 78, alignment: .center)
                            }
                        }

                        ForEach(regimes, id: \.self) { regime in
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                Text(regime.badgeLabel)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(theme.color(for: regime))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(width: 82, alignment: .leading)

                                ForEach(killzones, id: \.self) { kz in
                                    let cell = lookup["\(regime.rawValue)|\(kz.rawValue)"]
                                    heatmapTile(cell: cell, regime: regime, killzone: kz)
                                }
                            }
                        }
                    }
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                }

                if let active = selectedHeatmapCell {
                    Divider().overlay(theme.hairline)
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text("\(active.regime.badgeLabel) · \(active.killzone.displayName)")
                                .font(DesignTokens.Typography.secondary.weight(.bold))
                                .foregroundStyle(theme.textPrimary)
                            Spacer(minLength: DesignTokens.Spacing.xs)
                            Text(String(format: "Avg %+.2fR", active.averageR))
                                .font(DesignTokens.Typography.compactValue.weight(.bold))
                                .foregroundStyle(active.averageR >= 0 ? theme.positive : theme.negative)
                        }
                        WinRateBadgeView(
                            wins: active.wins,
                            totalResolved: active.totalResolved,
                            compact: false
                        )
                        if active.isLowConfidence {
                            Text("Low sample (<15 resolved trades) — treat cell estimate cautiously.")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.warning)
                        }
                    }
                    .padding(DesignTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    @ViewBuilder
    private func heatmapTile(
        cell: RegimeKillzoneCellStat?,
        regime: MarketRegime,
        killzone: KillzoneSession
    ) -> some View {
        if let cell, cell.totalResolved > 0 {
            let isSelected = (selectedHeatmapCell?.id == cell.id)
            let tone: Color = {
                if cell.winRate >= 0.55 { return theme.positive }
                if cell.winRate >= 0.45 { return theme.warning }
                return theme.negative
            }()
            let fillOpacity: Double = cell.isLowConfidence ? 0.10 : 0.18

            Button {
                selectedHeatmapCell = (selectedHeatmapCell?.id == cell.id) ? nil : cell
            } label: {
                VStack(spacing: 1) {
                    Text("\(Int((cell.winRate * 100.0).rounded()))%")
                        .font(DesignTokens.Typography.compactValue.weight(.bold))
                        .foregroundStyle(tone)
                    Text("n=\(cell.totalResolved)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                    Text(String(format: "%+.1fR", cell.averageR))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(cell.averageR >= 0 ? theme.positive : theme.negative)
                }
                .frame(width: 78, height: 48)
                .background(
                    tone.opacity(fillOpacity),
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        .strokeBorder(isSelected ? theme.accent : tone.opacity(0.32), lineWidth: isSelected ? 1.6 : 0.75)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(regime.badgeLabel) during \(killzone.displayName): \(Int((cell.winRate * 100).rounded())) percent win rate across \(cell.totalResolved) trades, average \(String(format: "%+.2f", cell.averageR)) R")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            Text("—")
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textTertiary)
                .frame(width: 78, height: 48)
                .background(
                    theme.surfaceElevated.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                )
                .accessibilityLabel("\(regime.badgeLabel) during \(killzone.displayName): no resolved trades")
        }
    }
}

#Preview("CalibrationReliabilityChartsView — Populated") {
    let calibrator = ConfidenceCalibrator(
        isActive: true,
        sampleCount: 142,
        slopeA: 1.35,
        interceptB: 0.18,
        oosBrierScore: 0.214,
        brierSkillScore: 0.118,
        expectedCalibrationError: 0.042,
        oosSampleCount: 42
    )
    let bins = [
        ReliabilityBinStat(id: "b50", label: "50–60%", binLower: 0.5, binUpper: 0.6, meanPredictedProbability: 0.55, empiricalWinRate: 0.52, sampleCount: 25, wins: 13, losses: 12, winRateCI: WilsonInterval.compute(wins: 13, total: 25), calibrationGap: -0.03),
        ReliabilityBinStat(id: "b60", label: "60–70%", binLower: 0.6, binUpper: 0.7, meanPredictedProbability: 0.65, empiricalWinRate: 0.67, sampleCount: 42, wins: 28, losses: 14, winRateCI: WilsonInterval.compute(wins: 28, total: 42), calibrationGap: 0.02),
        ReliabilityBinStat(id: "b70", label: "70–80%", binLower: 0.7, binUpper: 0.8, meanPredictedProbability: 0.75, empiricalWinRate: 0.71, sampleCount: 38, wins: 27, losses: 11, winRateCI: WilsonInterval.compute(wins: 27, total: 38), calibrationGap: -0.04)
    ]
    let drift = CalibrationDriftReport(
        baselineSampleCount: 92,
        recentSampleCount: 50,
        baselineWinRate: 0.64,
        recentWinRate: 0.60,
        winRateDelta: -0.04,
        baselineBrierScore: 0.210,
        recentBrierScore: 0.221,
        brierDelta: 0.011,
        isDrifting: false,
        statusLabel: "Calibration Stable",
        summaryText: "Recent 50-trade window tracks baseline accuracy closely."
    )
    let cells = [
        RegimeKillzoneCellStat(regime: .trending, killzone: .london, wins: 16, losses: 8, totalResolved: 24, winRate: 16.0 / 24.0, averageR: 0.72, winRateCI: WilsonInterval.compute(wins: 16, total: 24)),
        RegimeKillzoneCellStat(regime: .trending, killzone: .newYork, wins: 14, losses: 9, totalResolved: 23, winRate: 14.0 / 23.0, averageR: 0.54, winRateCI: WilsonInterval.compute(wins: 14, total: 23)),
        RegimeKillzoneCellStat(regime: .meanReverting, killzone: .asian, wins: 5, losses: 7, totalResolved: 12, winRate: 5.0 / 12.0, averageR: -0.18, winRateCI: WilsonInterval.compute(wins: 5, total: 12))
    ]

    ScrollView {
        CalibrationReliabilityChartsView(
            calibrator: calibrator,
            reliabilityBins: bins,
            driftReport: drift,
            heatmapCells: cells
        )
        .padding(DesignTokens.Spacing.md)
    }
    .themedCanvasBackground()
    .environment(\.designTheme, .resolve(colorScheme: .dark, themePreset: .champagneObsidian))
}
