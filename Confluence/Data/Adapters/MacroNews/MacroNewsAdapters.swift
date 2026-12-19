import Foundation
import os
import SignalEngine

private final class MacroNewsDateParserPool: @unchecked Sendable {
    static let shared = MacroNewsDateParserPool()

    private let lock = OSAllocatedUnfairLock()
    private let isoFrac: ISO8601DateFormatter
    private let isoPlain: ISO8601DateFormatter
    private let isoNoSeconds: DateFormatter
    private let dayFmt: DateFormatter
    private let newsFormatters: [DateFormatter]

    private init() {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.isoFrac = frac

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        self.isoPlain = plain

        let noSec = DateFormatter()
        noSec.locale = Locale(identifier: "en_US_POSIX")
        noSec.timeZone = TimeZone(secondsFromGMT: 0)
        noSec.dateFormat = "yyyy-MM-dd'T'HH:mmZZZZZ"
        self.isoNoSeconds = noSec

        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        self.dayFmt = day

        let patterns = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss zzz",
            "d MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm Z",
            "EEE, d MMM yyyy HH:mm zzz",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd HH:mm:ss"
        ]
        self.newsFormatters = patterns.map { fmt in
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = fmt
            return df
        }
    }

    func parseISOExact(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return lock.withLock {
            isoFrac.date(from: trimmed)
                ?? isoPlain.date(from: trimmed)
                ?? isoNoSeconds.date(from: trimmed)
        }
    }

    func parseDay(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return lock.withLock {
            dayFmt.date(from: trimmed)
        }
    }

    func parseNewsDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return lock.withLock {
            if let iso = isoFrac.date(from: trimmed) ?? isoPlain.date(from: trimmed) {
                return iso
            }
            for df in newsFormatters {
                if let d = df.date(from: trimmed) {
                    return d
                }
            }
            return nil
        }
    }
}

/// Primary Economic Calendar adapter (`biquote.io/api/calendar` with 24h disk cache fallback)
/// + disk-cached Forex Factory fallback (`nfs.faireconomy.media/ff_calendar_thisweek.json`
/// with >= 60m persisted cooldown, 24h offline fallback, and strict HTML "Request Denied" rejection).
public actor EconomicCalendarService {
    private let http: any HTTPTransport
    private let ffCacheURL: URL
    private let biquoteCacheURL: URL
    private let nowProvider: @Sendable () -> Date

    private var lastFFFetchDate: Date?
    private var lastFFAttemptDate: Date?
    private var cachedFFEvents: [EconomicEvent] = []
    private var didLoadFFCache: Bool = false

    private var lastBiquoteFetchDate: Date?
    private var cachedBiquoteEvents: [EconomicEvent] = []
    private var didLoadBiquoteCache: Bool = false

    public init(
        http: any HTTPTransport,
        cacheDirectory: URL? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        let dir = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.ffCacheURL = dir.appendingPathComponent("confluence_ff_calendar_cache.json")
        self.biquoteCacheURL = dir.appendingPathComponent("confluence_biquote_calendar_cache.json")
        self.nowProvider = nowProvider
    }

    private func ensureFFCacheLoaded() {
        guard !didLoadFFCache else { return }
        didLoadFFCache = true
        if let disk = Self.loadFFCache(from: self.ffCacheURL) {
            self.lastFFFetchDate = disk.fetchedAt
            self.lastFFAttemptDate = disk.lastAttemptAt ?? disk.fetchedAt
            self.cachedFFEvents = disk.events
        }
    }

    private func ensureBiquoteCacheLoaded() {
        guard !didLoadBiquoteCache else { return }
        didLoadBiquoteCache = true
        if let disk = Self.loadBiquoteCache(from: self.biquoteCacheURL) {
            self.lastBiquoteFetchDate = disk.fetchedAt
            self.cachedBiquoteEvents = disk.events
        }
    }

    private func filteredEvents(
        _ events: [EconomicEvent],
        countries: [String],
        minimumImportance: MacroImportance
    ) -> [EconomicEvent] {
        let countrySet = Set(countries.map { $0.uppercased() })
        return events.filter { ev in
            ev.importance >= minimumImportance &&
            (countrySet.isEmpty || countrySet.contains(ev.countryCode.uppercased()))
        }
    }

    public func fetchCalendarEvents(
        countries: [String] = ["US", "EU", "GB", "JP"],
        minimumImportance: MacroImportance = .medium
    ) async -> (events: [EconomicEvent], sourceLabel: String) {
        let now = nowProvider()
        do {
            let primary = try await fetchBiquoteCalendar(countries: countries, minimumImportance: minimumImportance)
            if !primary.isEmpty {
                ensureBiquoteCacheLoaded()
                self.cachedBiquoteEvents = primary
                self.lastBiquoteFetchDate = now
                Self.saveBiquoteCache(BiquoteDiskCache(fetchedAt: now, events: primary), to: biquoteCacheURL)
            }
            // Return cleanly even on legitimate empty HTTP 200 arrays (e.g. quiet weekends)
            // so we never hammer Forex Factory or waste its 60-minute persisted cooldown.
            return (primary, "biquote.io")
        } catch is CancellationError {
            return ([], "Cancelled")
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return ([], "Cancelled")
        } catch {
            if NetworkReachabilityMonitor.isOfflineError(error) {
                ensureBiquoteCacheLoaded()
                if let lastBq = lastBiquoteFetchDate,
                   now.timeIntervalSince(lastBq) <= 86_400.0,
                   !cachedBiquoteEvents.isEmpty {
                    let filtered = filteredEvents(cachedBiquoteEvents, countries: countries, minimumImportance: minimumImportance)
                    return (filtered, "biquote.io (Offline Cache)")
                }
                ensureFFCacheLoaded()
                if let last = lastFFFetchDate, now.timeIntervalSince(last) <= 86_400.0 {
                    let filtered = filteredEvents(cachedFFEvents, countries: countries, minimumImportance: minimumImportance)
                    return (filtered, "Forex Factory (Offline Cache)")
                }
                return ([], "Offline")
            }
            // Fall through cleanly to disk-cached Forex Factory schedule
        }

        let fallback = await fetchForexFactoryWithStrictCooldown()
        let filteredFF = filteredEvents(fallback, countries: countries, minimumImportance: minimumImportance)
        if !filteredFF.isEmpty {
            return (filteredFF, "Forex Factory (Schedule Fallback)")
        }
        // If FF is unavailable or inside cooldown with no FF events, serve 24h biquote disk cache if fresh
        ensureBiquoteCacheLoaded()
        if let lastBq = lastBiquoteFetchDate,
           now.timeIntervalSince(lastBq) <= 86_400.0,
           !cachedBiquoteEvents.isEmpty {
            let filteredBq = filteredEvents(cachedBiquoteEvents, countries: countries, minimumImportance: minimumImportance)
            return (filteredBq, "biquote.io (Disk Cache Fallback)")
        }
        return ([], "Forex Factory (Schedule Fallback)")
    }

    public func fetchBiquoteCalendar(
        countries: [String],
        minimumImportance: MacroImportance
    ) async throws -> [EconomicEvent] {
        var comps = URLComponents(string: "https://biquote.io/api/calendar")!
        comps.queryItems = [
            URLQueryItem(name: "countries", value: countries.joined(separator: ",")),
            URLQueryItem(name: "importance", value: minimumImportance.rawValue),
            URLQueryItem(name: "limit", value: "200")
        ]
        guard let url = comps.url else { throw NetworkAdapterError.invalidURL("biquote calendar") }
        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        return try Self.parseBiquoteCalendarJSON(data: res.data)
    }

    /// Strictly `biquote.io`-only actuals refresh used by the post-release polling booster.
    /// NEVER invokes Forex Factory or touches its >= 60-minute persisted cooldown.
    /// Merges `actual` and `revisedPrevious` by `semanticKey` without ever coercing `nil` to `0`.
    public func fetchBiquoteActualsUpdate(
        countries: [String] = ["US", "EU", "GB", "JP"],
        minimumImportance: MacroImportance = .medium
    ) async -> (events: [EconomicEvent], didPublishNewActual: Bool, sourceLabel: String)? {
        guard !Task.isCancelled else { return nil }
        let now = nowProvider()
        let freshEvents: [EconomicEvent]
        do {
            freshEvents = try await fetchBiquoteCalendar(countries: countries, minimumImportance: minimumImportance)
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }

        ensureBiquoteCacheLoaded()
        var mergedByKey: [String: EconomicEvent] = Dictionary(
            cachedBiquoteEvents.map { ($0.semanticKey, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var didPublishNewActual = false
        for fresh in freshEvents {
            if let existing = mergedByKey[fresh.semanticKey] {
                if existing.actual == nil && fresh.actual != nil {
                    didPublishNewActual = true
                }
                let mergedEvent = EconomicEvent(
                    semanticKey: fresh.semanticKey,
                    source: .biquote,
                    upstreamEventId: fresh.upstreamEventId ?? existing.upstreamEventId,
                    countryCode: fresh.countryCode,
                    currency: fresh.currency,
                    name: fresh.name,
                    canonicalIndicator: fresh.canonicalIndicator ?? existing.canonicalIndicator,
                    importance: fresh.importance,
                    timeMode: fresh.timeMode,
                    scheduledEpochSeconds: fresh.scheduledEpochSeconds,
                    unit: fresh.unit ?? existing.unit,
                    multiplier: fresh.multiplier ?? existing.multiplier,
                    actual: fresh.actual ?? existing.actual,
                    forecast: fresh.forecast ?? existing.forecast,
                    previous: fresh.previous ?? existing.previous,
                    revisedPrevious: fresh.revisedPrevious ?? existing.revisedPrevious,
                    supportsActualRelease: true
                )
                mergedByKey[fresh.semanticKey] = mergedEvent
            } else {
                if fresh.actual != nil {
                    didPublishNewActual = true
                }
                mergedByKey[fresh.semanticKey] = fresh
            }
        }

        let mergedSorted = mergedByKey.values.sorted { lhs, rhs in
            if lhs.scheduledEpochSeconds != rhs.scheduledEpochSeconds {
                return lhs.scheduledEpochSeconds < rhs.scheduledEpochSeconds
            }
            return lhs.semanticKey < rhs.semanticKey
        }

        if !mergedSorted.isEmpty {
            self.cachedBiquoteEvents = mergedSorted
            self.lastBiquoteFetchDate = now
            Self.saveBiquoteCache(BiquoteDiskCache(fetchedAt: now, events: mergedSorted), to: biquoteCacheURL)
        }

        let visible = filteredEvents(mergedSorted, countries: countries, minimumImportance: minimumImportance)
        return (visible, didPublishNewActual, "biquote.io")
    }

    private struct FlexibleOptionalDouble: Decodable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self.value = nil
                return
            }
            if let d = try? container.decode(Double.self) {
                self.value = d.isFinite ? d : nil
                return
            }
            if let s = try? container.decode(String.self) {
                self.value = EconomicCalendarService.parseNumericString(s)
                return
            }
            self.value = nil
        }
    }

    /// Builds a collision-free macro event semantic key combining country, canonical indicator tag,
    /// normalized title slug, and UTC minute bucket so simultaneous releases (e.g., CPI m/m & CPI y/y,
    /// Initial & Continuing Jobless Claims, Retail Sales & Core Retail Sales) stay distinct while
    /// exact duplicate rows collapse deterministically.
    public static func makeSemanticKey(
        countryCode: String,
        name: String,
        canonical: CanonicalMacroIndicator?,
        date: Date
    ) -> String {
        let normalizedCountry = countryCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let foldedName = trimmedName
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        let asciiSlug = foldedName
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let titleSlug = asciiSlug.isEmpty
            ? "h_\(stableFNV1aHex(trimmedName.lowercased()))"
            : asciiSlug
        let minuteBucket = Int(date.timeIntervalSince1970 / 60.0)
        let canonicalPrefix = canonical?.rawValue ?? "other"
        return "\(normalizedCountry)|\(canonicalPrefix)|\(titleSlug)|\(minuteBucket)"
    }

    public static func parseBiquoteCalendarJSON(data: Data) throws -> [EconomicEvent] {
        struct Row: Decodable {
            let id: String?
            let eventId: String?
            let time: String
            let countryCode: String
            let currency: String
            let name: String
            let importance: String
            let unit: String?
            let multiplier: String?
            let actual: FlexibleOptionalDouble?
            let forecast: FlexibleOptionalDouble?
            let previous: FlexibleOptionalDouble?
            let revisedPrevious: FlexibleOptionalDouble?
            let timeMode: String?
        }

        let rows = try JSONDecoder().decode([Row].self, from: data)

        var dedup: [String: EconomicEvent] = [:]
        for r in rows {
            guard let date = MacroNewsDateParserPool.shared.parseISOExact(r.time) else { continue }
            let imp = MacroImportance(rawValue: r.importance.lowercased()) ?? .low
            let mode = CalendarTimeMode(rawValue: (r.timeMode ?? "exact").lowercased()) ?? .tentative
            let canonical = MacroPolarityTable.canonicalIndicator(for: r.name)
            let normalizedCountry = r.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let normalizedCurrency = r.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let semanticKey = makeSemanticKey(
                countryCode: normalizedCountry,
                name: r.name,
                canonical: canonical,
                date: date
            )

            let ev = EconomicEvent(
                semanticKey: semanticKey,
                source: .biquote,
                upstreamEventId: r.eventId ?? r.id,
                countryCode: normalizedCountry,
                currency: normalizedCurrency,
                name: r.name,
                canonicalIndicator: canonical,
                importance: imp,
                timeMode: mode,
                scheduledEpochSeconds: date.timeIntervalSince1970,
                unit: r.unit,
                multiplier: r.multiplier,
                actual: r.actual?.value,                   // Strictly nil if unpublished; NEVER 0
                forecast: r.forecast?.value,
                previous: r.previous?.value,
                revisedPrevious: r.revisedPrevious?.value,
                supportsActualRelease: true
            )
            if let existing = dedup[semanticKey] {
                if ev.actual != nil {
                    dedup[semanticKey] = ev
                } else if existing.actual == nil {
                    let existingScore = (existing.isExactClock ? 2 : 0) + (existing.forecast != nil ? 1 : 0) + (existing.previous != nil ? 1 : 0)
                    let incomingScore = (ev.isExactClock ? 2 : 0) + (ev.forecast != nil ? 1 : 0) + (ev.previous != nil ? 1 : 0)
                    if incomingScore >= existingScore {
                        dedup[semanticKey] = ev
                    }
                }
            } else {
                dedup[semanticKey] = ev
            }
        }
        return dedup.values.sorted { lhs, rhs in
            if lhs.scheduledEpochSeconds != rhs.scheduledEpochSeconds {
                return lhs.scheduledEpochSeconds < rhs.scheduledEpochSeconds
            }
            return lhs.semanticKey < rhs.semanticKey
        }
    }

    public func fetchForexFactoryWithStrictCooldown() async -> [EconomicEvent] {
        ensureFFCacheLoaded()
        let now = nowProvider()
        let previousAttempt = lastFFAttemptDate
        // Enforce strict >= 60-minute refresh cooldown (including after errors and across relaunches)
        // to never trip FF's "Request Denied" HTML block.
        if let lastAttempt = lastFFAttemptDate ?? lastFFFetchDate, now.timeIntervalSince(lastAttempt) < 3_600.0 {
            if let lastSuccess = lastFFFetchDate, now.timeIntervalSince(lastSuccess) <= 86_400.0 {
                return cachedFFEvents
            }
            return []
        }
        self.lastFFAttemptDate = now

        do {
            let url = URL(string: "https://nfs.faireconomy.media/ff_calendar_thisweek.json")!
            let res = try await http.send(URLRequest(url: url), maxRetries: 0)
            let contentType = res.headers.first(where: { $0.key.lowercased() == "content-type" })?.value
            let parsed = try Self.parseForexFactoryPayload(data: res.data, contentType: contentType)
            self.cachedFFEvents = parsed
            self.lastFFFetchDate = now
            Self.saveFFCache(FFDiskCache(fetchedAt: now, lastAttemptAt: now, events: parsed), to: ffCacheURL)
            return parsed
        } catch is CancellationError {
            self.lastFFAttemptDate = previousAttempt
            if let last = lastFFFetchDate, now.timeIntervalSince(last) <= 86_400.0 {
                return cachedFFEvents
            }
            return []
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            self.lastFFAttemptDate = previousAttempt
            if let last = lastFFFetchDate, now.timeIntervalSince(last) <= 86_400.0 {
                return cachedFFEvents
            }
            return []
        } catch {
            // Persist attempt timestamp so relaunch does not hammer Forex Factory inside 60m cooldown
            Self.saveFFCache(
                FFDiskCache(fetchedAt: lastFFFetchDate, lastAttemptAt: now, events: cachedFFEvents),
                to: ffCacheURL
            )
            // 24-hour offline disk cache fallback
            if let last = lastFFFetchDate, now.timeIntervalSince(last) <= 86_400.0 {
                return cachedFFEvents
            }
            return []
        }
    }

    /// Validates both Content-Type and leading `[` byte (BOM-safe) so HTTP 200 HTML "Request Denied" pages
    /// are safely rejected instead of corrupting the calendar cache.
    public static func parseForexFactoryPayload(data: Data, contentType: String?) throws -> [EconomicEvent] {
        if let ct = contentType?.lowercased(), ct.contains("text/html") {
            throw NetworkAdapterError.htmlRateLimitPage("nfs.faireconomy.media")
        }
        var idx = data.startIndex
        if data.count >= 3, data[idx] == 0xEF, data[data.index(idx, offsetBy: 1)] == 0xBB, data[data.index(idx, offsetBy: 2)] == 0xBF {
            idx = data.index(idx, offsetBy: 3)
        }
        while idx < data.endIndex, [0x20, 0x09, 0x0A, 0x0D].contains(data[idx]) {
            idx = data.index(after: idx)
        }
        guard idx < data.endIndex, data[idx] == UInt8(ascii: "[") else {
            throw NetworkAdapterError.htmlRateLimitPage("nfs.faireconomy.media")
        }

        struct FFRow: Decodable {
            let title: String
            let country: String
            let date: String
            let impact: String
            let forecast: String?
            let previous: String?
        }
        let rows = try JSONDecoder().decode([FFRow].self, from: Data(data[idx...]))

        var dedup: [String: EconomicEvent] = [:]
        for r in rows {
            let trimmedDate = r.date.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasTimeComponent = trimmedDate.contains("T")
            let exactDate: Date? = hasTimeComponent
                ? MacroNewsDateParserPool.shared.parseISOExact(trimmedDate)
                : nil
            let parsedExactTime = (exactDate != nil)
            guard let date = exactDate ?? MacroNewsDateParserPool.shared.parseDay(String(trimmedDate.prefix(10))) else {
                continue
            }
            let impactLower = r.impact.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let titleLower = r.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let imp: MacroImportance
            switch impactLower {
            case "high": imp = .high
            case "medium": imp = .medium
            default: imp = .low
            }

            let parsedForecast = parseNumericString(r.forecast)
            let parsedPrevious = parseNumericString(r.previous)
            let isMidnightPlaceholder = trimmedDate.contains("T00:00:00")
            let timeMode: CalendarTimeMode
            if impactLower == "holiday" || impactLower == "non-economic" || titleLower.contains("holiday") {
                timeMode = .date
            } else if !parsedExactTime {
                // Strict AGENTS.md compliance: never emit `.exact` when exact time parsing failed
                // and fell back to a 00:00:00 UTC date-only timestamp.
                timeMode = .date
            } else if titleLower.contains("tentative") ||
                      titleLower.contains("all day") ||
                      titleLower.contains("day 1") ||
                      titleLower.contains("day 2") ||
                      trimmedDate.lowercased().contains("tentative") {
                timeMode = .tentative
            } else if isMidnightPlaceholder && parsedForecast == nil && parsedPrevious == nil {
                timeMode = .tentative
            } else {
                timeMode = .exact
            }

            let ccy = r.country.uppercased()
            let countryCode: String
            switch ccy {
            case "USD": countryCode = "US"
            case "EUR": countryCode = "EU"
            case "GBP": countryCode = "GB"
            case "JPY": countryCode = "JP"
            default: countryCode = String(ccy.prefix(2))
            }
            let canonical = MacroPolarityTable.canonicalIndicator(for: r.title)
            let semanticKey = makeSemanticKey(
                countryCode: countryCode,
                name: r.title,
                canonical: canonical,
                date: date
            )

            let ev = EconomicEvent(
                semanticKey: semanticKey,
                source: .forexFactory,
                countryCode: countryCode,
                currency: ccy,
                name: r.title,
                canonicalIndicator: canonical,
                importance: imp,
                timeMode: timeMode,
                scheduledEpochSeconds: date.timeIntervalSince1970,
                actual: nil, // Forex Factory weekly export carries NO actual column
                forecast: parsedForecast,
                previous: parsedPrevious,
                supportsActualRelease: false
            )
            if let existing = dedup[semanticKey] {
                let existingScore = (existing.isExactClock ? 2 : 0) + (existing.forecast != nil ? 1 : 0) + (existing.previous != nil ? 1 : 0)
                let incomingScore = (ev.isExactClock ? 2 : 0) + (ev.forecast != nil ? 1 : 0) + (ev.previous != nil ? 1 : 0)
                if incomingScore >= existingScore {
                    dedup[semanticKey] = ev
                }
            } else {
                dedup[semanticKey] = ev
            }
        }
        return dedup.values.sorted { lhs, rhs in
            if lhs.scheduledEpochSeconds != rhs.scheduledEpochSeconds {
                return lhs.scheduledEpochSeconds < rhs.scheduledEpochSeconds
            }
            return lhs.semanticKey < rhs.semanticKey
        }
    }

    /// Parses calendar numeric strings supporting leading signs, leading currency prefixes (`$`, `£`, `€`, `¥`),
    /// thousands commas, trailing `%`, and magnitude suffixes (`K`, `M`, `B`, `T`), while rejecting malformed
    /// internal currency symbols (e.g. `"1$2"` -> `nil`) and never coercing empty/null strings to `0`.
    internal static func parseNumericString(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        var work = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !work.isEmpty else { return nil }

        var sign: Double = 1.0
        var sawSign = false
        var sawCurrencyPrefix = false
        let currencySymbols: Set<Character> = ["$", "£", "€", "¥"]

        // Peel optional leading sign and at most one leading currency symbol (in either `-$1.2B` or `$-1.2B` order)
        while let first = work.first {
            if !sawSign && (first == "-" || first == "+") {
                sign = (first == "-") ? -1.0 : 1.0
                sawSign = true
                work.removeFirst()
                work = work.trimmingCharacters(in: .whitespaces)
            } else if !sawCurrencyPrefix && currencySymbols.contains(first) {
                sawCurrencyPrefix = true
                work.removeFirst()
                work = work.trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }

        if work.hasSuffix("%") {
            work.removeLast()
            work = work.trimmingCharacters(in: .whitespaces)
        }
        guard !work.isEmpty else { return nil }

        // Reject any remaining currency symbols or internal signs so strings like "1$2" fail safely
        if work.contains(where: { currencySymbols.contains($0) || $0 == "+" || $0 == "-" }) {
            return nil
        }

        let cleaned = work.replacingOccurrences(of: ",", with: "")
        let upper = cleaned.uppercased()
        let multiplier: Double
        let numericPart: String
        if upper.hasSuffix("T") {
            multiplier = 1_000_000_000_000.0
            numericPart = String(cleaned.dropLast())
        } else if upper.hasSuffix("B") {
            multiplier = 1_000_000_000.0
            numericPart = String(cleaned.dropLast())
        } else if upper.hasSuffix("M") {
            multiplier = 1_000_000.0
            numericPart = String(cleaned.dropLast())
        } else if upper.hasSuffix("K") {
            multiplier = 1_000.0
            numericPart = String(cleaned.dropLast())
        } else {
            multiplier = 1.0
            numericPart = cleaned
        }

        let core = numericPart.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty, let base = Double(core), base.isFinite else { return nil }
        return sign * base * multiplier
    }

    private struct FFDiskCache: Codable {
        let fetchedAt: Date?
        let lastAttemptAt: Date?
        let events: [EconomicEvent]

        init(fetchedAt: Date?, lastAttemptAt: Date? = nil, events: [EconomicEvent]) {
            self.fetchedAt = fetchedAt
            self.lastAttemptAt = lastAttemptAt ?? fetchedAt
            self.events = events
        }
    }

    private struct BiquoteDiskCache: Codable {
        let fetchedAt: Date
        let events: [EconomicEvent]
    }

    private static func loadFFCache(from url: URL) -> FFDiskCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FFDiskCache.self, from: data)
    }

    private static func saveFFCache(_ cache: FFDiskCache, to url: URL) {
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func loadBiquoteCache(from url: URL) -> BiquoteDiskCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BiquoteDiskCache.self, from: data)
    }

    private static func saveBiquoteCache(_ cache: BiquoteDiskCache, to url: URL) {
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Breaking News & Sentiment Radar aggregating `cryptocurrency.cv` (`/api/breaking`, `/api/news`, `/api/fear-greed`
/// with `alternative.me` fallback), `biquote.io/api/news/market` (filtering Hacker News noise),
/// optional Finnhub `/api/v1/news`, and native `XMLParser` financial RSS fallback.
public actor BreakingNewsService {
    private let http: any HTTPTransport

    public init(http: any HTTPTransport) {
        self.http = http
    }

    /// Parses news timestamps across ISO-8601 (with/without fractional seconds) and RFC 2822
    /// (both double-digit and single-digit days). Returns `nil` when missing/unparseable or implausible
    /// so stale articles NEVER fabricate `Date()` (`now`) into live catalyst fusion.
    public static func parseNewsTimestamp(
        _ raw: String?,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> TimeInterval? {
        guard let raw, let parsed = MacroNewsDateParserPool.shared.parseNewsDate(raw) else {
            return nil
        }
        let sec = parsed.timeIntervalSince1970
        let minPlausibleEpoch: TimeInterval = 946_684_800 // 2000-01-01T00:00:00Z
        guard sec.isFinite, sec >= minPlausibleEpoch, sec <= nowEpochSeconds + 86_400.0 else {
            return nil
        }
        return sec
    }

    public func fetchNewsAndSentiment(finnhubAPIKey: String?) async -> (items: [BreakingNewsItem], fearGreed: FearGreedSnapshot?) {
        async let cryptoNewsTask = fetchCryptoCVNews()
        async let macroNewsTask = fetchBiquoteMarketNews()
        async let rssNewsTask = fetchFinancialRSS()
        async let finnhubTask = fetchFinnhubNews(apiKey: finnhubAPIKey)
        async let fgTask = fetchFearGreed()

        let combined = await (cryptoNewsTask + macroNewsTask + rssNewsTask + finnhubTask)
        let fg = await fgTask

        // Deduplicate by normalized title prefix and sort newest-first
        var seen = Set<String>()
        var unique: [BreakingNewsItem] = []
        for item in combined.sorted(by: { $0.publishedEpochSeconds > $1.publishedEpochSeconds }) {
            let norm = String(item.title.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(48))
            if !seen.contains(norm) {
                seen.insert(norm)
                unique.append(item)
            }
        }
        return (Array(unique.prefix(60)), fg)
    }

    private func fetchCryptoCVNews() async -> [BreakingNewsItem] {
        var results: [BreakingNewsItem] = []
        for endpoint in ["https://cryptocurrency.cv/api/breaking", "https://cryptocurrency.cv/api/news?limit=15"] {
            guard let url = URL(string: endpoint),
                  let res = try? await http.send(URLRequest(url: url), maxRetries: 1)
            else { continue }
            results.append(contentsOf: Self.parseCryptoCVArticles(data: res.data))
        }
        return results
    }

    public static func parseCryptoCVArticles(data: Data) -> [BreakingNewsItem] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rawList: [[String: Any]]
        if let arr = obj as? [[String: Any]] {
            rawList = arr
        } else if let dict = obj as? [String: Any],
                  let arr = (dict["articles"] ?? dict["news"] ?? dict["data"]) as? [[String: Any]] {
            rawList = arr
        } else {
            return []
        }

        let now = Date().timeIntervalSince1970
        return rawList.compactMap { row in
            guard let rawTitle = row["title"] as? String else { return nil }
            let title = SimpleRSSParser.stripHTMLAndDecodeEntities(rawTitle)
            guard !title.isEmpty else { return nil }
            let link = (row["link"] ?? row["url"]) as? String
            let source = (row["source"] ?? row["publisher"]) as? String ?? "cryptocurrency.cv"
            let rawDesc = (row["description"] ?? row["summary"]) as? String
            let desc = rawDesc.map(SimpleRSSParser.stripHTMLAndDecodeEntities)
            let pubStr = (row["pubDate"] ?? row["publishedAt"] ?? row["published_at"]) as? String
            // Drop articles with missing or unparseable timestamps rather than fabricating `now`
            guard let epoch = parseNewsTimestamp(pubStr, nowEpochSeconds: now) else { return nil }
            let id = "cv-\(stableFNV1aHex(title))"
            return HeadlineSentimentClassifier.classify(
                id: id, title: title, summary: desc, source: source, url: link, publishedEpochSeconds: epoch
            )
        }
    }

    private func fetchBiquoteMarketNews() async -> [BreakingNewsItem] {
        guard let url = URL(string: "https://biquote.io/api/news/market?language=en&country=US&maxResults=25"),
              let res = try? await http.send(URLRequest(url: url), maxRetries: 1)
        else { return [] }

        struct BQArticle: Decodable {
            let title: String
            let description: String?
            let url: String?
            let publisher: String?
            let publishedDate: String?
        }
        guard let rows = try? JSONDecoder().decode([BQArticle].self, from: res.data) else { return [] }
        let now = Date().timeIntervalSince1970

        return rows.compactMap { row in
            // Filter out generic Hacker News stories interleaved by biquote's market news endpoint
            if let pub = row.publisher, pub.caseInsensitiveCompare("Hacker News") == .orderedSame {
                return nil
            }
            let title = SimpleRSSParser.stripHTMLAndDecodeEntities(row.title)
            guard !title.isEmpty else { return nil }
            guard let epoch = Self.parseNewsTimestamp(row.publishedDate, nowEpochSeconds: now) else {
                return nil
            }
            let desc = row.description.map(SimpleRSSParser.stripHTMLAndDecodeEntities)
            return HeadlineSentimentClassifier.classify(
                id: "bq-\(stableFNV1aHex(title))",
                title: title,
                summary: desc,
                source: row.publisher ?? "biquote Market",
                url: row.url,
                publishedEpochSeconds: epoch
            )
        }
    }

    private func fetchFinnhubNews(apiKey: String?) async -> [BreakingNewsItem] {
        guard let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let url = URL(string: "https://finnhub.io/api/v1/news?category=general")
        else { return [] }
        var req = URLRequest(url: url)
        req.setValue(key, forHTTPHeaderField: "X-Finnhub-Token")
        guard let res = try? await http.send(req, maxRetries: 1) else { return [] }

        struct FHItem: Decodable {
            let id: Int
            let headline: String
            let summary: String?
            let source: String?
            let url: String?
            let datetime: TimeInterval
        }
        guard let rows = try? JSONDecoder().decode([FHItem].self, from: res.data) else { return [] }
        let now = Date().timeIntervalSince1970
        return rows.prefix(20).compactMap { row in
            let title = SimpleRSSParser.stripHTMLAndDecodeEntities(row.headline)
            guard !title.isEmpty,
                  row.datetime.isFinite,
                  row.datetime >= 946_684_800,
                  row.datetime <= now + 86_400.0
            else { return nil }
            let summary = row.summary.map(SimpleRSSParser.stripHTMLAndDecodeEntities)
            return HeadlineSentimentClassifier.classify(
                id: "fh-\(row.id)",
                title: title,
                summary: summary,
                source: row.source ?? "Finnhub",
                url: row.url,
                publishedEpochSeconds: row.datetime
            )
        }
    }

    private func fetchFinancialRSS() async -> [BreakingNewsItem] {
        let feeds: [(name: String, url: String)] = [
            ("FXStreet", "https://www.fxstreet.com/rss/news"),
            ("CoinDesk", "https://www.coindesk.com/arc/outboundfeeds/rss/")
        ]
        var collected: [BreakingNewsItem] = []
        for feed in feeds {
            guard let url = URL(string: feed.url),
                  let res = try? await http.send(URLRequest(url: url), maxRetries: 0)
            else { continue }
            let parser = SimpleRSSParser(sourceName: feed.name)
            collected.append(contentsOf: parser.parse(data: res.data).prefix(10))
        }
        return collected
    }

    private func fetchFearGreed() async -> FearGreedSnapshot? {
        // Primary: verified cryptocurrency.cv route `/api/fear-greed`
        if let url = URL(string: "https://cryptocurrency.cv/api/fear-greed"),
           let res = try? await http.send(URLRequest(url: url), maxRetries: 1),
           let root = try? JSONSerialization.jsonObject(with: res.data) as? [String: Any],
           let current = root["current"] as? [String: Any] {
            let parsedVal: Int? = {
                if let i = current["value"] as? Int { return i }
                if let d = current["value"] as? Double, d.isFinite { return Int(d.rounded()) }
                if let s = current["value"] as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
                return nil
            }()
            if let val = parsedVal {
                let label = (current["valueClassification"] as? String) ?? classifyFG(val)
                let rawTs: Double = {
                    if let d = current["timestamp"] as? Double, d.isFinite { return d }
                    if let i = current["timestamp"] as? Int { return Double(i) }
                    if let s = current["timestamp"] as? String, let d = Double(s), d.isFinite { return d }
                    return Date().timeIntervalSince1970
                }()
                let ts = (rawTs > 10_000_000_000.0) ? (rawTs / 1_000.0) : rawTs
                return FearGreedSnapshot(value: val, classification: label, updatedEpochSeconds: ts, source: "cryptocurrency.cv")
            }
        }

        // Keyless fallback: Alternative.me public Fear & Greed API
        if let url = URL(string: "https://api.alternative.me/fng/?limit=1"),
           let res = try? await http.send(URLRequest(url: url), maxRetries: 1) {
            struct AltResp: Decodable {
                struct Item: Decodable {
                    let value: String
                    let value_classification: String
                    let timestamp: String
                }
                let data: [Item]
            }
            if let decoded = try? JSONDecoder().decode(AltResp.self, from: res.data),
               let first = decoded.data.first,
               let val = Int(first.value) {
                return FearGreedSnapshot(
                    value: val,
                    classification: first.value_classification,
                    updatedEpochSeconds: Double(first.timestamp) ?? Date().timeIntervalSince1970,
                    source: "Alternative.me"
                )
            }
        }
        return nil
    }

    private func classifyFG(_ v: Int) -> String {
        if v <= 20 { return "Extreme Fear" }
        if v <= 40 { return "Fear" }
        if v <= 60 { return "Neutral" }
        if v <= 80 { return "Greed" }
        return "Extreme Greed"
    }
}

internal final class SimpleRSSParser: NSObject, XMLParserDelegate {
    private let sourceName: String
    private let nowEpochSeconds: TimeInterval
    private var items: [BreakingNewsItem] = []
    private var elementStack: [String] = []
    private var inItem = false
    private var currentTitle = ""
    private var currentLink = ""
    private var currentDesc = ""
    private var currentPubDate = ""

    private static let scriptStyleRegex = try? NSRegularExpression(
        pattern: #"(?is)<(script|style)\b[^>]*>.*?</\1>"#,
        options: []
    )
    private static let blockBreakTagRegex = try? NSRegularExpression(
        pattern: #"(?i)</?(?:p|div|br|li|tr|h[1-6])\b[^>]*>"#,
        options: []
    )
    private static let anyHTMLTagRegex = try? NSRegularExpression(
        pattern: #"</?[a-zA-Z][a-zA-Z0-9:-]*(?:\s[^>]*)?/?>|<!--[\s\S]*?-->"#,
        options: []
    )
    private static let numericEntityRegex = try? NSRegularExpression(
        pattern: #"&#(?:x([0-9a-fA-F]+)|([0-9]+));"#,
        options: []
    )
    private static let whitespaceCollapseRegex = try? NSRegularExpression(
        pattern: #"\s+"#,
        options: []
    )

    init(sourceName: String, nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) {
        self.sourceName = sourceName
        self.nowEpochSeconds = nowEpochSeconds
    }

    func parse(data: Data) -> [BreakingNewsItem] {
        items = []
        elementStack = []
        inItem = false
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return items
    }

    /// Strips raw HTML/XHTML tags and decodes common named & numeric HTML entities cleanly.
    internal static func stripHTMLAndDecodeEntities(_ raw: String) -> String {
        var text = raw
        if let regex = scriptStyleRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }
        if let regex = blockBreakTagRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }
        if let regex = anyHTMLTagRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }

        // Decode numeric HTML entities (decimal `&#39;` and hex `&#x27;`)
        if let regex = numericEntityRegex {
            let ns = text as NSString
            let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var result = text
                for match in matches.reversed() {
                    guard let fullRange = Range(match.range, in: result) else { continue }
                    var scalarValue: UInt32? = nil
                    if match.range(at: 1).location != NSNotFound,
                       let hexRange = Range(match.range(at: 1), in: result) {
                        scalarValue = UInt32(result[hexRange], radix: 16)
                    } else if match.range(at: 2).location != NSNotFound,
                              let decRange = Range(match.range(at: 2), in: result) {
                        scalarValue = UInt32(result[decRange], radix: 10)
                    }
                    if let val = scalarValue, let scalar = UnicodeScalar(val) {
                        result.replaceSubrange(fullRange, with: String(scalar))
                    }
                }
                text = result
            }
        }

        let namedEntities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
            ("&rsquo;", "'"),
            ("&lsquo;", "'"),
            ("&rdquo;", "\""),
            ("&ldquo;", "\""),
            ("&amp;", "&")
        ]
        for (entity, replacement) in namedEntities {
            if text.contains(entity) {
                text = text.replacingOccurrences(of: entity, with: replacement)
            }
        }

        if let regex = whitespaceCollapseRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let lower = elementName.lowercased()
        elementStack.append(lower)
        if lower == "item" {
            inItem = true
            currentTitle = ""
            currentLink = ""
            currentDesc = ""
            currentPubDate = ""
        } else if inItem && isInsideDirectItemChild("description") && (lower == "p" || lower == "br" || lower == "div" || lower == "li") {
            currentDesc += " "
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        appendText(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard inItem, let string = String(data: CDATABlock, encoding: .utf8) else { return }
        appendText(string)
    }

    private func isDirectChildOfItem(_ tag: String) -> Bool {
        guard elementStack.count >= 2 else { return false }
        return elementStack[elementStack.count - 1] == tag && elementStack[elementStack.count - 2] == "item"
    }

    private func isInsideDirectItemChild(_ tag: String) -> Bool {
        guard let itemIdx = elementStack.lastIndex(of: "item") else { return false }
        let childIdx = itemIdx + 1
        guard childIdx < elementStack.count else { return false }
        return elementStack[childIdx] == tag
    }

    private func appendText(_ string: String) {
        if elementStack.contains("script") || elementStack.contains("style") {
            return
        }
        if isDirectChildOfItem("title") {
            currentTitle += string
        } else if isDirectChildOfItem("link") {
            currentLink += string
        } else if isDirectChildOfItem("pubdate") {
            currentPubDate += string
        } else if isInsideDirectItemChild("description") {
            currentDesc += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let lower = elementName.lowercased()
        if inItem && isInsideDirectItemChild("description") && (lower == "p" || lower == "br" || lower == "div" || lower == "li") {
            currentDesc += " "
        }
        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        if lower == "item" {
            inItem = false
            let title = Self.stripHTMLAndDecodeEntities(currentTitle)
            guard !title.isEmpty else { return }
            let rawPub = currentPubDate.trimmingCharacters(in: .whitespacesAndNewlines)
            // Drop unparseable-date articles instead of fabricating `Date()` (`now`) into catalyst fusion
            guard let epoch = BreakingNewsService.parseNewsTimestamp(rawPub, nowEpochSeconds: nowEpochSeconds) else {
                return
            }
            let summary = Self.stripHTMLAndDecodeEntities(currentDesc)
            let cleanLink = currentLink.trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(
                HeadlineSentimentClassifier.classify(
                    id: "rss-\(sourceName)-\(stableFNV1aHex(title))",
                    title: title,
                    summary: summary.isEmpty ? nil : summary,
                    source: sourceName,
                    url: cleanLink.isEmpty ? nil : cleanLink,
                    publishedEpochSeconds: epoch
                )
            )
        }
    }
}

/// Deterministic, crash-free 64-bit FNV-1a hex digest for stable cross-launch news item IDs.
private func stableFNV1aHex(_ input: String) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    let prime: UInt64 = 0x100000001b3
    for byte in input.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* prime
    }
    return String(format: "%016llx", hash)
}
