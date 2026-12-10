import Foundation
import SignalEngine

/// Lock-free, Swift 6 `Sendable` date/time formatter using `Date.VerbatimFormatStyle`.
/// Eliminates hot-path `DateFormatter()` allocations on the main thread.
public enum TimeDisplayFormatter {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let utcTimeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

    private static let dateTime24Format: Date.FormatString = "\(month: .abbreviated) \(day: .defaultDigits), \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
    private static let dateTime12Format: Date.FormatString = "\(month: .abbreviated) \(day: .defaultDigits), \(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))"
    private static let shortTime24Format: Date.FormatString = "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
    private static let shortTime12Format: Date.FormatString = "\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))"
    private static let compact24Format: Date.FormatString = "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
    private static let compact12Format: Date.FormatString = "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))"

    private static let dateTime24UTC = Date.VerbatimFormatStyle(format: dateTime24Format, locale: posixLocale, timeZone: utcTimeZone, calendar: gregorianCalendar)
    private static let dateTime12UTC = Date.VerbatimFormatStyle(format: dateTime12Format, locale: posixLocale, timeZone: utcTimeZone, calendar: gregorianCalendar)
    private static let shortTime24UTC = Date.VerbatimFormatStyle(format: shortTime24Format, locale: posixLocale, timeZone: utcTimeZone, calendar: gregorianCalendar)
    private static let shortTime12UTC = Date.VerbatimFormatStyle(format: shortTime12Format, locale: posixLocale, timeZone: utcTimeZone, calendar: gregorianCalendar)
    private static let compact24UTC = Date.VerbatimFormatStyle(format: compact24Format, locale: posixLocale, timeZone: utcTimeZone, calendar: gregorianCalendar)
    private static let compact12UTC = Date.VerbatimFormatStyle(format: compact12Format, locale: posixLocale, timeZone: utcTimeZone, calendar: gregorianCalendar)

    private static func format(
        epochSeconds: TimeInterval,
        formatString: Date.FormatString,
        utcCached: Date.VerbatimFormatStyle,
        useUTC: Bool
    ) -> String {
        guard epochSeconds.isFinite else { return "—" }
        let date = Date(timeIntervalSince1970: epochSeconds)
        if useUTC {
            return utcCached.format(date) + " UTC"
        }
        let style = Date.VerbatimFormatStyle(
            format: formatString,
            locale: posixLocale,
            timeZone: TimeZone.current,
            calendar: gregorianCalendar
        )
        return style.format(date)
    }

    public static func formatDateTime(
        epochSeconds: TimeInterval,
        use24Hour: Bool,
        useUTC: Bool
    ) -> String {
        format(
            epochSeconds: epochSeconds,
            formatString: use24Hour ? dateTime24Format : dateTime12Format,
            utcCached: use24Hour ? dateTime24UTC : dateTime12UTC,
            useUTC: useUTC
        )
    }

    public static func formatShortTime(
        epochSeconds: TimeInterval,
        use24Hour: Bool,
        useUTC: Bool
    ) -> String {
        format(
            epochSeconds: epochSeconds,
            formatString: use24Hour ? shortTime24Format : shortTime12Format,
            utcCached: use24Hour ? shortTime24UTC : shortTime12UTC,
            useUTC: useUTC
        )
    }

    public static func formatCompactStamp(
        epochSeconds: TimeInterval,
        use24Hour: Bool,
        useUTC: Bool
    ) -> String {
        format(
            epochSeconds: epochSeconds,
            formatString: use24Hour ? compact24Format : compact12Format,
            utcCached: use24Hour ? compact24UTC : compact12UTC,
            useUTC: useUTC
        )
    }

    /// Formats the signal generation timestamp (falling back to `barCloseEpochSeconds` ONLY when
    /// `generatedAtEpochSeconds` is non-finite or `<= 0`) plus relative age from that same timestamp
    /// (e.g., `Given 2:10 PM (12m ago)` or `Given Dec 2, 11:00 PM (5h ago)`).
    public static func formatSignalGivenTime(
        generatedAtEpochSeconds: TimeInterval,
        barCloseEpochSeconds: TimeInterval,
        nowEpochSeconds: TimeInterval,
        use24Hour: Bool,
        useUTC: Bool
    ) -> String {
        let anchor: TimeInterval
        if generatedAtEpochSeconds.isFinite && generatedAtEpochSeconds > 0 {
            anchor = generatedAtEpochSeconds
        } else if barCloseEpochSeconds.isFinite && barCloseEpochSeconds > 0 {
            anchor = barCloseEpochSeconds
        } else {
            return "Given —"
        }
        return formatSignalGivenTime(
            epochSeconds: anchor,
            nowEpochSeconds: nowEpochSeconds,
            use24Hour: use24Hour,
            useUTC: useUTC
        )
    }

    /// Formats a single signal timestamp plus relative age (e.g., `Given 2:10 PM (12m ago)`).
    public static func formatSignalGivenTime(
        barCloseEpochSeconds: TimeInterval,
        nowEpochSeconds: TimeInterval,
        use24Hour: Bool,
        useUTC: Bool
    ) -> String {
        formatSignalGivenTime(
            epochSeconds: barCloseEpochSeconds,
            nowEpochSeconds: nowEpochSeconds,
            use24Hour: use24Hour,
            useUTC: useUTC
        )
    }

    private static func formatSignalGivenTime(
        epochSeconds: TimeInterval,
        nowEpochSeconds: TimeInterval,
        use24Hour: Bool,
        useUTC: Bool
    ) -> String {
        guard epochSeconds.isFinite, epochSeconds > 0 else { return "Given —" }
        var cal = gregorianCalendar
        cal.timeZone = useUTC ? utcTimeZone : TimeZone.current
        let signalDate = Date(timeIntervalSince1970: epochSeconds)
        let nowDate = Date(timeIntervalSince1970: nowEpochSeconds.isFinite ? nowEpochSeconds : epochSeconds)
        let sameDay = cal.isDate(signalDate, inSameDayAs: nowDate)

        let stamp = sameDay
            ? formatShortTime(epochSeconds: epochSeconds, use24Hour: use24Hour, useUTC: useUTC)
            : formatDateTime(epochSeconds: epochSeconds, use24Hour: use24Hour, useUTC: useUTC)

        let age = max(0.0, nowEpochSeconds - epochSeconds)
        let relative = age < 60.0
            ? "just now"
            : "\(TradeValidityEvaluator.formatCompactDuration(age)) ago"
        return "Given \(stamp) (\(relative))"
    }

    /// Formats remaining or expired timeframe validity duration (e.g. `18m left` or `Expired 6m ago`).
    public static func formatValidityCountdown(remainingSeconds: TimeInterval) -> String {
        guard remainingSeconds.isFinite else { return "Expired" }
        if remainingSeconds > 0 {
            return "\(TradeValidityEvaluator.formatCompactDuration(remainingSeconds)) left"
        }
        let overdue = abs(remainingSeconds)
        if overdue < 60.0 {
            return "Expired"
        }
        return "Expired \(TradeValidityEvaluator.formatCompactDuration(overdue)) ago"
    }
}
