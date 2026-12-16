import Foundation
import SignalEngine

/// Primary Economic Calendar adapter (`biquote.io/api/calendar`) + disk-cached Forex Factory fallback
/// (`nfs.faireconomy.media/ff_calendar_thisweek.json` with >= 60m cooldown, 24h offline fallback,
/// and strict HTML "Request Denied" rejection).
public actor EconomicCalendarService {
    private let http: any HTTPTransport
    private let ffCacheURL: URL
    private var lastFFFetchDate: Date?
    private var cachedFFEvents: [EconomicEvent] = []
    private var didLoadFFCache: Bool = false

    public init(http: any HTTPTransport, cacheDirectory: URL? = nil) {
        self.http = http
        let dir = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.ffCacheURL = dir.appendingPathComponent("confluence_ff_calendar_cache.json")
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

    public func fetchCalendarEvents(
        countries: [String] = ["US", "EU", "GB", "JP"],
        minimumImportance: MacroImportance = .medium
    ) async -> (events: [EconomicEvent], sourceLabel: String) {
        do {
            let primary = try await fetchBiquoteCalendar(countries: countries, minimumImportance: minimumImportance)
            if !primary.isEmpty {
                return (primary, "biquote.io")
            }
        } catch is CancellationError {
            return ([], "Cancelled")
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return ([], "Cancelled")
        } catch {
            if NetworkReachabilityMonitor.isOfflineError(error) {
                ensureFFCacheLoaded()
                let now = Date()
                if let last = lastFFFetchDate, now.timeIntervalSince(last) <= 86_400.0 {
                    let countrySet = Set(countries.map { $0.uppercased() })
                    let filtered = cachedFFEvents.filter { ev in
                        ev.importance >= minimumImportance &&
                        (countrySet.isEmpty || countrySet.contains(ev.countryCode.uppercased()))
                    }
                    return (filtered, "Forex Factory (Offline Cache)")
                }
                return ([], "Offline")
            }
            // Fall through cleanly to disk-cached Forex Factory schedule
        }

        let countrySet = Set(countries.map { $0.uppercased() })
        let fallback = await fetchForexFactoryWithStrictCooldown()
        let filtered = fallback.filter { ev in
            ev.importance >= minimumImportance &&
            (countrySet.isEmpty || countrySet.contains(ev.countryCode.uppercased()))
        }
        return (filtered, "Forex Factory (Schedule Fallback)")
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
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    self.value = nil
                } else if let parsed = Double(trimmed.replacingOccurrences(of: ",", with: "")), parsed.isFinite {
                    self.value = parsed
                } else {
                    self.value = nil
                }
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
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoStd = ISO8601DateFormatter()

        var dedup: [String: EconomicEvent] = [:]
        for r in rows {
            guard let date = isoFrac.date(from: r.time) ?? isoStd.date(from: r.time) else { continue }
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

    private var lastFFAttemptDate: Date? = nil

    public func fetchForexFactoryWithStrictCooldown() async -> [EconomicEvent] {
        ensureFFCacheLoaded()
        let now = Date()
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
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = TimeZone(secondsFromGMT: 0)
        dayFmt.dateFormat = "yyyy-MM-dd"

        var dedup: [String: EconomicEvent] = [:]
        for r in rows {
            let trimmedDate = r.date.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasTimeComponent = trimmedDate.contains("T")
            guard let date = iso.date(from: trimmedDate) ?? dayFmt.date(from: String(trimmedDate.prefix(10))) else {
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
            } else if !hasTimeComponent {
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

    private static func parseNumericString(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        let multiplier: Double
        let numericPart: String
        if upper.hasSuffix("T") {
            multiplier = 1_000_000_000_000.0
            numericPart = String(trimmed.dropLast())
        } else if upper.hasSuffix("B") {
            multiplier = 1_000_000_000.0
            numericPart = String(trimmed.dropLast())
        } else if upper.hasSuffix("M") {
            multiplier = 1_000_000.0
            numericPart = String(trimmed.dropLast())
        } else if upper.hasSuffix("K") {
            multiplier = 1_000.0
            numericPart = String(trimmed.dropLast())
        } else {
            multiplier = 1.0
            numericPart = trimmed
        }
        guard let base = Double(numericPart.trimmingCharacters(in: .whitespaces)), base.isFinite else { return nil }
        return base * multiplier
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

    private static func loadFFCache(from url: URL) -> FFDiskCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FFDiskCache.self, from: data)
    }

    private static func saveFFCache(_ cache: FFDiskCache, to url: URL) {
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

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoStd = ISO8601DateFormatter()

        return rawList.compactMap { row in
            guard let title = row["title"] as? String, !title.isEmpty else { return nil }
            let link = (row["link"] ?? row["url"]) as? String
            let source = (row["source"] ?? row["publisher"]) as? String ?? "cryptocurrency.cv"
            let desc = (row["description"] ?? row["summary"]) as? String
            let pubStr = (row["pubDate"] ?? row["publishedAt"] ?? row["published_at"]) as? String
            let epoch = pubStr.flatMap { isoFrac.date(from: $0) ?? isoStd.date(from: $0) }?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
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
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoStd = ISO8601DateFormatter()

        return rows.compactMap { row in
            // Filter out generic Hacker News stories interleaved by biquote's market news endpoint
            if let pub = row.publisher, pub.caseInsensitiveCompare("Hacker News") == .orderedSame {
                return nil
            }
            let epoch = row.publishedDate.flatMap { isoFrac.date(from: $0) ?? isoStd.date(from: $0) }?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
            return HeadlineSentimentClassifier.classify(
                id: "bq-\(stableFNV1aHex(row.title))",
                title: row.title,
                summary: row.description,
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
        return rows.prefix(20).map { row in
            HeadlineSentimentClassifier.classify(
                id: "fh-\(row.id)",
                title: row.headline,
                summary: row.summary,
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
           let current = root["current"] as? [String: Any],
           let val = current["value"] as? Int {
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

private final class SimpleRSSParser: NSObject, XMLParserDelegate {
    private let sourceName: String
    private var items: [BreakingNewsItem] = []
    private var inItem = false
    private var currentElement = ""
    private var currentTitle = ""
    private var currentLink = ""
    private var currentDesc = ""
    private var currentPubDate = ""

    init(sourceName: String) {
        self.sourceName = sourceName
    }

    func parse(data: Data) -> [BreakingNewsItem] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName.lowercased()
        if currentElement == "item" {
            inItem = true
            currentTitle = ""
            currentLink = ""
            currentDesc = ""
            currentPubDate = ""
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

    private func appendText(_ string: String) {
        switch currentElement {
        case "title": currentTitle += string
        case "link": currentLink += string
        case "description": currentDesc += string
        case "pubdate": currentPubDate += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        currentElement = ""
        if elementName.lowercased() == "item" {
            inItem = false
            let title = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            let epoch = parseRSSDate(currentPubDate.trimmingCharacters(in: .whitespacesAndNewlines)) ?? Date().timeIntervalSince1970
            items.append(
                HeadlineSentimentClassifier.classify(
                    id: "rss-\(sourceName)-\(stableFNV1aHex(title))",
                    title: title,
                    summary: currentDesc.trimmingCharacters(in: .whitespacesAndNewlines),
                    source: sourceName,
                    url: currentLink.trimmingCharacters(in: .whitespacesAndNewlines),
                    publishedEpochSeconds: epoch
                )
            )
        }
    }

    private func parseRSSDate(_ raw: String) -> TimeInterval? {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        ] {
            df.dateFormat = fmt
            if let d = df.date(from: raw) {
                return d.timeIntervalSince1970
            }
        }
        return nil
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
