import SwiftUI
import SignalEngine

// MARK: - SessionStatusStripView (iOS 27 Content-Layer Live Session, Holiday & Scan Progress Strip)

/// Compact (~44pt) Content-Layer terminal status strip displaying the active DST-correct
/// institutional Killzone, NYSE full/early-close holiday status, and live determinate scan progress.
/// Driven by a battery-safe 60-second `TimelineView` (zero 1s idle timers, zero glass/blur).
public struct SessionStatusStripView: View {
    public let isScanning: Bool
    public let completedAssets: Int
    public let totalAssets: Int
    public let currentSymbol: String?
    public let useUTCTimeZone: Bool

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        isScanning: Bool,
        completedAssets: Int,
        totalAssets: Int,
        currentSymbol: String?,
        useUTCTimeZone: Bool = false
    ) {
        self.isScanning = isScanning
        self.completedAssets = completedAssets
        self.totalAssets = totalAssets
        self.currentSymbol = currentSymbol
        self.useUTCTimeZone = useUTCTimeZone
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            stripContent(at: timeline.date)
        }
    }

    @ViewBuilder
    private func stripContent(at nowDate: Date) -> some View {
        let nowEpoch = nowDate.timeIntervalSince1970
        let killzone = SessionCalendar.killzone(at: nowEpoch)
        let nyComps = MarketHolidayCalendar.newYorkCalendar.dateComponents([.year, .month, .day], from: nowDate)
        let nyseHoliday = MarketHolidayCalendar.nyseHoliday(
            year: nyComps.year ?? 2026,
            month: nyComps.month ?? 1,
            day: nyComps.day ?? 1
        )
        let clockText = TimeDisplayFormatter.formatShortTime(
            epochSeconds: nowEpoch,
            use24Hour: true,
            useUTC: useUTCTimeZone
        )
        let kzStyle = killzoneVisuals(for: killzone)

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            if isScanning {
                scanningRow(clockText: clockText, killzone: killzone, kzStyle: kzStyle)
            } else {
                idleSessionRow(
                    killzone: killzone,
                    kzStyle: kzStyle,
                    holiday: nyseHoliday,
                    clockText: clockText
                )
            }

            if let holiday = nyseHoliday, isScanning {
                holidayPill(holiday)
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(killzone: killzone, holiday: nyseHoliday, clockText: clockText))
    }

    @ViewBuilder
    private func idleSessionRow(
        killzone: KillzoneSession,
        kzStyle: (icon: String, color: Color),
        holiday: MarketHolidayEntry?,
        clockText: String
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    killzoneBadge(killzone: killzone, style: kzStyle)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    clockLabel(clockText)
                }
                if let holiday {
                    holidayPill(holiday)
                }
            }
        } else {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                killzoneBadge(killzone: killzone, style: kzStyle)

                if let holiday {
                    holidayPill(holiday)
                }

                Spacer(minLength: DesignTokens.Spacing.xs)

                clockLabel(clockText)
            }
        }
    }

    @ViewBuilder
    private func scanningRow(
        clockText: String,
        killzone: KillzoneSession,
        kzStyle: (icon: String, color: Color)
    ) -> some View {
        let safeTotal = max(totalAssets, 1)
        let clampedCompleted = min(max(completedAssets, 0), safeTotal)
        let symbolSuffix = currentSymbol.flatMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : " · \(trimmed)"
        } ?? ""
        let scanLabel = "Scanning \(clampedCompleted)/\(safeTotal)\(symbolSuffix)"

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                Label(scanLabel, systemImage: "dot.radiowaves.left.and.right")
                    .font(DesignTokens.Typography.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(theme.accent)
                    .lineLimit(1)

                Spacer(minLength: DesignTokens.Spacing.xs)

                Text("\(killzone.displayName) · \(clockText)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }

            ProgressView(value: Double(clampedCompleted), total: Double(safeTotal))
                .progressViewStyle(.linear)
                .tint(theme.accent)
                .accessibilityHidden(true)
        }
    }

    private func killzoneBadge(killzone: KillzoneSession, style: (icon: String, color: Color)) -> some View {
        HStack(spacing: DesignTokens.Spacing.xxs) {
            Image(systemName: style.icon)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(style.color)
                .accessibilityHidden(true)
            Text(killzone.displayName)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(killzone.isPrimeLiquidity ? style.color : theme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, DesignTokens.Spacing.xs)
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .background(
            killzone.isPrimeLiquidity ? style.color.opacity(0.14) : theme.surfaceElevated,
            in: Capsule()
        )
    }

    private func holidayPill(_ holiday: MarketHolidayEntry) -> some View {
        let isFullClose = (holiday.kind == .fullClose)
        let icon = isFullClose ? "calendar.badge.exclamationmark" : "clock.badge.exclamationmark"
        let text = isFullClose ? "NYSE Closed · \(holiday.name)" : "13:00 ET Early Close · \(holiday.name)"

        return Label(text, systemImage: icon)
            .font(DesignTokens.Typography.caption.weight(.semibold))
            .foregroundStyle(theme.warning)
            .lineLimit(1)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(theme.warning.opacity(0.14), in: Capsule())
    }

    private func clockLabel(_ clockText: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.xxs) {
            Image(systemName: "clock")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textTertiary)
                .accessibilityHidden(true)
            Text(clockText)
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
        }
    }

    private func killzoneVisuals(for killzone: KillzoneSession) -> (icon: String, color: Color) {
        switch killzone {
        case .london:
            return ("globe.europe.africa.fill", theme.accent)
        case .newYork, .nyOpen, .usRTH:
            return ("building.columns.fill", theme.positive)
        case .londonClose:
            return ("sunset.fill", theme.accent)
        case .asian:
            return ("globe.asia.australia.fill", theme.neutralAccent)
        case .cryptoFunding:
            return ("bolt.circle.fill", theme.warning)
        case .usLunch, .offSession:
            return ("moon.zzz.fill", theme.textSecondary)
        }
    }

    private func accessibilityText(
        killzone: KillzoneSession,
        holiday: MarketHolidayEntry?,
        clockText: String
    ) -> String {
        var parts = ["Active session \(killzone.displayName)", "time \(clockText)"]
        if let holiday {
            let kindLabel = holiday.kind == .fullClose ? "NYSE full close" : "NYSE 13:00 ET early close"
            parts.append("\(kindLabel) for \(holiday.name)")
        }
        if isScanning {
            let safeTotal = max(totalAssets, 1)
            let clampedCompleted = min(max(completedAssets, 0), safeTotal)
            let symPart = currentSymbol.map { ", evaluating \($0)" } ?? ""
            parts.append("Scanning \(clampedCompleted) of \(safeTotal) assets\(symPart)")
        }
        return parts.joined(separator: ", ")
    }
}

#Preview("SessionStatusStripView — Idle & Scanning") {
    VStack(spacing: DesignTokens.Spacing.md) {
        SessionStatusStripView(
            isScanning: false,
            completedAssets: 0,
            totalAssets: 12,
            currentSymbol: nil,
            useUTCTimeZone: true
        )
        SessionStatusStripView(
            isScanning: true,
            completedAssets: 7,
            totalAssets: 12,
            currentSymbol: "XAU/USD",
            useUTCTimeZone: false
        )
    }
    .padding(DesignTokens.Spacing.md)
    .themedCanvasBackground()
    .environment(\.designTheme, .resolve(colorScheme: .dark, themePreset: .champagneObsidian))
}
