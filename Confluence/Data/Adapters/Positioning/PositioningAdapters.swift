import Foundation
import os
import SignalEngine

private final class PositioningDateParserPool: @unchecked Sendable {
    static let shared = PositioningDateParserPool()

    private let lock = OSAllocatedUnfairLock()
    private let yyyyMMdd: DateFormatter

    private init() {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd"
        self.yyyyMMdd = df
    }

    func parseDay(_ raw: String) -> Date? {
        lock.withLock { yyyyMMdd.date(from: raw) }
    }
}

/// Keyless OKX public v5 derivatives positioning adapter (funding rate, funding history, live OI,
/// and UTC-aligned OI history using `1Dutc` for daily bars and respecting the 1,440-bar cap).
public actor OKXPositioningAdapter {
    private let http: any HTTPTransport
    private var cache: [String: (fetchedAt: Date, ttlSeconds: TimeInterval, snapshot: OKXDerivativesSnapshot)] = [:]
    private var topTraderRatioCache: [String: (fetchedAt: Date, ratio: Double)] = [:]
    private let cacheTTLSeconds: TimeInterval = 300.0
    private let partialCacheTTLSeconds: TimeInterval = 60.0

    public init(http: any HTTPTransport) {
        self.http = http
    }

    private nonisolated static func normalizeOKXPeriod(_ period: String) -> String {
        switch period {
        case "6H", "12H", "1D", "1W", "1M":
            return "\(period)utc"
        default:
            return period
        }
    }

    public func fetchSnapshot(instId: String, period: String = "1H", forceRefresh: Bool = false) async throws -> OKXDerivativesSnapshot {
        // Guard against OKX UTC+8 offset bug: normalize >= 6H periods to UTC suffix
        let safePeriod = Self.normalizeOKXPeriod(period)
        let cacheKey = "\(instId)|\(safePeriod)"
        let now = Date()
        if !forceRefresh, let entry = cache[cacheKey], now.timeIntervalSince(entry.fetchedAt) < entry.ttlSeconds {
            return entry.snapshot
        }

        async let liveFundingResult = fetchCurrentFundingResult(instId: instId)
        async let fundingHistResult = fetchFundingHistoryResult(instId: instId)
        async let liveOIResult = fetchLiveOIResult(instId: instId)
        async let oiHistResult = fetchOIHistoryResult(instId: instId, period: safePeriod)

        let (rLiveFunding, rFundingHist, rLiveOI, rOIHist) = await (
            liveFundingResult, fundingHistResult, liveOIResult, oiHistResult
        )

        // Propagate task cancellation immediately
        try rethrowIfCancelled(rLiveFunding)
        try rethrowIfCancelled(rFundingHist)
        try rethrowIfCancelled(rLiveOI)
        try rethrowIfCancelled(rOIHist)

        var succeededCount = 0
        var firstError: Error? = nil

        let liveFunding: CurrentFundingPayload?
        switch rLiveFunding {
        case .success(let v):
            liveFunding = v
            succeededCount += 1
        case .failure(let err):
            liveFunding = nil
            firstError = firstError ?? err
        }

        let fundingHist: [OKXFundingPoint]
        switch rFundingHist {
        case .success(let v):
            fundingHist = v
            succeededCount += 1
        case .failure(let err):
            fundingHist = []
            firstError = firstError ?? err
        }

        let liveOI: Double?
        switch rLiveOI {
        case .success(let v):
            liveOI = v
            succeededCount += 1
        case .failure(let err):
            liveOI = nil
            firstError = firstError ?? err
        }

        let oiHist: [OKXOpenInterestPoint]
        switch rOIHist {
        case .success(let v):
            oiHist = v
            succeededCount += 1
        case .failure(let err):
            oiHist = []
            firstError = firstError ?? err
        }

        let hasAnyData = (liveFunding != nil) || !fundingHist.isEmpty || (liveOI != nil) || !oiHist.isEmpty
        guard succeededCount > 0, hasAnyData else {
            throw firstError ?? NetworkAdapterError.decodingFailed("OKX positioning returned no usable data for \(instId)")
        }

        let resolvedFundingRate = liveFunding?.rate ?? fundingHist.last?.fundingRate ?? 0.0
        let snap = OKXDerivativesSnapshot(
            instId: instId,
            currentFundingRate: resolvedFundingRate,
            nextFundingTimeEpochSeconds: liveFunding?.nextTime,
            liveOpenInterestUSD: liveOI,
            fundingHistory: fundingHist,
            openInterestHistory: oiHist,
            fetchedAtEpochSeconds: Date().timeIntervalSince1970
        )
        let ttl = (succeededCount == 4) ? cacheTTLSeconds : partialCacheTTLSeconds
        cache[cacheKey] = (Date(), ttl, snap)
        return snap
    }

    private struct CurrentFundingPayload: Sendable {
        let rate: Double
        let nextTime: TimeInterval?
    }

    private func fetchCurrentFundingResult(instId: String) async -> Result<CurrentFundingPayload, Error> {
        do {
            return .success(try await fetchCurrentFunding(instId: instId))
        } catch {
            return .failure(error)
        }
    }

    private func fetchFundingHistoryResult(instId: String) async -> Result<[OKXFundingPoint], Error> {
        do {
            return .success(try await fetchFundingHistory(instId: instId))
        } catch {
            return .failure(error)
        }
    }

    private func fetchLiveOIResult(instId: String) async -> Result<Double?, Error> {
        do {
            return .success(try await fetchLiveOI(instId: instId))
        } catch {
            return .failure(error)
        }
    }

    private func fetchOIHistoryResult(instId: String, period: String) async -> Result<[OKXOpenInterestPoint], Error> {
        do {
            return .success(try await fetchOIHistory(instId: instId, period: period))
        } catch {
            return .failure(error)
        }
    }

    private func rethrowIfCancelled<T>(_ result: Result<T, Error>) throws {
        if case .failure(let err) = result {
            if err is CancellationError {
                throw CancellationError()
            }
            if let urlErr = err as? URLError, urlErr.code == .cancelled {
                throw urlErr
            }
        }
    }

    private func makeOKXURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "www.okx.com"
        comps.path = path
        comps.queryItems = queryItems
        guard let url = comps.url else {
            throw NetworkAdapterError.invalidURL("OKX \(path)")
        }
        return url
    }

    private func fetchCurrentFunding(instId: String) async throws -> CurrentFundingPayload {
        let url = try makeOKXURL(path: "/api/v5/public/funding-rate", queryItems: [
            URLQueryItem(name: "instId", value: instId)
        ])
        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        struct Resp: Decodable {
            struct Item: Decodable {
                let fundingRate: String
                let nextFundingTime: String?
            }
            let code: String?
            let msg: String?
            let data: [Item]?
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
        if let code = decoded.code, code != "0" {
            throw NetworkAdapterError.decodingFailed("OKX funding-rate code=\(code) \(decoded.msg ?? "")")
        }
        guard let item = decoded.data?.first, let rate = Double(item.fundingRate), rate.isFinite else {
            throw NetworkAdapterError.decodingFailed("OKX funding-rate empty")
        }
        let nextSec = item.nextFundingTime.flatMap(Double.init).flatMap { $0.isFinite ? $0 / 1000.0 : nil }
        return CurrentFundingPayload(rate: rate, nextTime: nextSec)
    }

    private func fetchFundingHistory(instId: String) async throws -> [OKXFundingPoint] {
        let url = try makeOKXURL(path: "/api/v5/public/funding-rate-history", queryItems: [
            URLQueryItem(name: "instId", value: instId),
            URLQueryItem(name: "limit", value: "100")
        ])
        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        struct Resp: Decodable {
            struct Item: Decodable {
                let fundingTime: String
                let fundingRate: String
                let realizedRate: String?
            }
            let code: String?
            let msg: String?
            let data: [Item]?
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
        if let code = decoded.code, code != "0" {
            throw NetworkAdapterError.decodingFailed("OKX funding-rate-history code=\(code) \(decoded.msg ?? "")")
        }
        return (decoded.data ?? []).compactMap { item in
            guard let ms = Double(item.fundingTime), ms.isFinite,
                  let rate = Double(item.fundingRate), rate.isFinite
            else { return nil }
            let realized = item.realizedRate.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
            return OKXFundingPoint(
                fundingTimeEpochSeconds: ms / 1000.0,
                fundingRate: rate,
                realizedRate: realized
            )
        }.sorted { $0.fundingTimeEpochSeconds < $1.fundingTimeEpochSeconds }
    }

    private func fetchLiveOI(instId: String) async throws -> Double? {
        let url = try makeOKXURL(path: "/api/v5/public/open-interest", queryItems: [
            URLQueryItem(name: "instType", value: "SWAP"),
            URLQueryItem(name: "instId", value: instId)
        ])
        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        struct Resp: Decodable {
            struct Item: Decodable { let oiUsd: String? }
            let code: String?
            let msg: String?
            let data: [Item]?
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
        if let code = decoded.code, code != "0" {
            throw NetworkAdapterError.decodingFailed("OKX open-interest code=\(code) \(decoded.msg ?? "")")
        }
        return decoded.data?.first?.oiUsd.flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    private func fetchOIHistory(instId: String, period: String) async throws -> [OKXOpenInterestPoint] {
        // Respect OKX 100 rows/call and 1,440 max history cap
        let url = try makeOKXURL(path: "/api/v5/rubik/stat/contracts/open-interest-history", queryItems: [
            URLQueryItem(name: "instId", value: instId),
            URLQueryItem(name: "period", value: period),
            URLQueryItem(name: "limit", value: "100")
        ])
        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        struct Resp: Decodable {
            let code: String?
            let msg: String?
            let data: [[String]]?
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
        if let code = decoded.code, code != "0" {
            throw NetworkAdapterError.decodingFailed("OKX open-interest-history code=\(code) \(decoded.msg ?? "")")
        }
        return (decoded.data ?? []).prefix(1_440).compactMap { row in
            guard row.count >= 4,
                  let ms = Double(row[0]), ms.isFinite,
                  let oi = Double(row[1]), oi.isFinite, oi >= 0,
                  let oiCcy = Double(row[2]), oiCcy.isFinite, oiCcy >= 0,
                  let oiUsd = Double(row[3]), oiUsd.isFinite, oiUsd >= 0
            else { return nil }
            return OKXOpenInterestPoint(
                timestampEpochSeconds: ms / 1000.0,
                openInterestContracts: oi,
                openInterestCoin: oiCcy,
                openInterestUSD: oiUsd,
                period: period
            )
        }.sorted { $0.timestampEpochSeconds < $1.timestampEpochSeconds }
    }

    /// Separate cached OKX rubik top-trader long/short account ratio fetch (300s TTL, graceful `nil` on error).
    /// Intentionally decoupled from `fetchSnapshot(instId:period:forceRefresh:)` so core funding/OI stays strictly 4 requests.
    public func fetchTopTraderLongShortRatio(
        instId: String,
        period: String = "1H",
        forceRefresh: Bool = false
    ) async -> Double? {
        guard !Task.isCancelled else { return nil }
        let safePeriod = Self.normalizeOKXPeriod(period)
        let cacheKey = "\(instId)|\(safePeriod)"
        let now = Date()
        if !forceRefresh,
           let entry = topTraderRatioCache[cacheKey],
           now.timeIntervalSince(entry.fetchedAt) < cacheTTLSeconds {
            return entry.ratio
        }

        do {
            let url = try makeOKXURL(
                path: "/api/v5/rubik/stat/contracts/long-short-account-ratio-contract-top-trader",
                queryItems: [
                    URLQueryItem(name: "instId", value: instId),
                    URLQueryItem(name: "period", value: safePeriod),
                    URLQueryItem(name: "limit", value: "24")
                ]
            )
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            if Task.isCancelled { return nil }
            struct Resp: Decodable {
                let code: String?
                let msg: String?
                let data: [[String]]?
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
            if let code = decoded.code, code != "0" {
                return nil
            }
            let parsedPoints: [(tsMs: Double, ratio: Double)] = (decoded.data ?? []).compactMap { row in
                guard row.count >= 2,
                      let tsMs = Double(row[0]), tsMs.isFinite,
                      let ratio = Double(row[1]), ratio.isFinite, ratio > 0
                else { return nil }
                return (tsMs, ratio)
            }.sorted { $0.tsMs < $1.tsMs }
            guard let latest = parsedPoints.last else { return nil }
            topTraderRatioCache[cacheKey] = (Date(), latest.ratio)
            return latest.ratio
        } catch is CancellationError {
            return nil
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return nil
        } catch {
            return nil
        }
    }
}

/// Weekly disk-cached CFTC Commitments of Traders Socrata JSON adapter (`72hh-3qpy` Disaggregated
/// & `gpe5-46if` Traders in Financial Futures). Handles Socrata's string-encoded numbers and stamps
/// Friday 20:30 UTC publication time (deferred to Monday 20:30 UTC on US federal/market holidays)
/// so historical replay has zero Tuesday-to-Friday lookahead bias.
public actor CFTCCOTAdapter {
    private let http: any HTTPTransport
    private let cacheURL: URL
    private let nowProvider: @Sendable () -> Date
    private var memoryCache: [String: [CFTCCOTRecord]] = [:]
    private var lastFetchedAt: Date?
    private var lastDisaggFetchedAt: Date?
    private var lastTFFFetchedAt: Date?
    private var didLoadDiskCache: Bool = false
    private var unknownCodeExpiresAt: [String: Date] = [:]

    private static let unknownCodeNegativeCacheTTLSeconds: TimeInterval = 24 * 3_600

    internal var lastFetchedTimestampsForTesting: (disagg: Date?, tff: Date?, aggregate: Date?) {
        (lastDisaggFetchedAt, lastTFFFetchedAt, lastFetchedAt)
    }

    internal func isNegativelyCachedForTesting(_ contractCode: String) -> Bool {
        unknownCodeExpiresAt[contractCode] != nil
    }

    public init(
        http: any HTTPTransport,
        cacheDirectory: URL? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        let dir = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheURL = dir.appendingPathComponent("confluence_cftc_cot_cache.json")
        self.nowProvider = nowProvider
    }

    /// True when the given calendar date is an NYSE full-close holiday OR a US federal holiday
    /// (including Columbus Day, Veterans Day observed, and Fri Dec 31 observed New Year's Day)
    /// that delays CFTC's weekly COT publication from Friday 20:30 UTC to the next business day.
    public static func isUSFederalOrMarketHoliday(year: Int, month: Int, day: Int) -> Bool {
        if MarketHolidayCalendar.nyseHoliday(year: year, month: month, day: day)?.kind == .fullClose {
            return true
        }
        let cal = MarketHolidayCalendar.utcCalendar
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let date = cal.date(from: comps) else { return false }
        let weekday = cal.component(.weekday, from: date) // 1 = Sun, 2 = Mon ... 6 = Fri, 7 = Sat
        guard (2...6).contains(weekday) else { return false }

        // Columbus Day: 2nd Monday of October (Oct 8-14)
        if month == 10 && weekday == 2 && (8...14).contains(day) {
            return true
        }
        // Veterans Day: Nov 11 (observed Fri Nov 10 if Sat, Mon Nov 12 if Sun)
        if month == 11 {
            if day == 11 { return true }
            if day == 10 && weekday == 6 { return true }
            if day == 12 && weekday == 2 { return true }
        }
        // Federal New Year's Day observed on Friday Dec 31 when Jan 1 falls on Saturday
        if month == 12 && day == 31 && weekday == 6 {
            return true
        }
        return false
    }

    /// Computes the exact CFTC release timestamp (20:30 UTC) for the week containing the given Friday UTC date,
    /// deferring to the following Monday (or next non-holiday weekday) 20:30 UTC when Friday is a US federal/market holiday.
    public static func publicationDate(forFridayUTC fridayStartOfDayUTC: Date) -> Date {
        let utcCal = MarketHolidayCalendar.utcCalendar
        var releaseDay = fridayStartOfDayUTC
        var safety = 0
        while safety < 7 {
            let comps = utcCal.dateComponents([.year, .month, .day, .weekday], from: releaseDay)
            let weekday = comps.weekday ?? 6
            let isWeekend = (weekday == 1 || weekday == 7)
            let isHoliday: Bool
            if let y = comps.year, let m = comps.month, let d = comps.day {
                isHoliday = isUSFederalOrMarketHoliday(year: y, month: m, day: d)
            } else {
                isHoliday = false
            }
            if !isWeekend && !isHoliday {
                break
            }
            releaseDay = utcCal.date(byAdding: .day, value: 1, to: releaseDay) ?? releaseDay.addingTimeInterval(86_400)
            safety += 1
        }
        return releaseDay.addingTimeInterval(20.5 * 3_600.0)
    }

    /// Computes the most recent official CFTC COT publication boundary `<= now` (Friday 20:30 UTC,
    /// deferred to Monday 20:30 UTC when Friday is a US federal/market holiday).
    public static func latestReleaseBoundary(asOf now: Date) -> Date {
        let utcCal = MarketHolidayCalendar.utcCalendar
        let startOfToday = utcCal.startOfDay(for: now)
        let weekday = utcCal.component(.weekday, from: startOfToday) // 1=Sun .. 6=Fri, 7=Sat
        // Days elapsed since the most recent Friday on or before today (Fri=0, Sat=1, Sun=2, Mon=3, Tue=4, Wed=5, Thu=6)
        let daysSinceFriday = (weekday - 6 + 7) % 7
        let mostRecentFriday = utcCal.date(byAdding: .day, value: -daysSinceFriday, to: startOfToday)
            ?? startOfToday.addingTimeInterval(-TimeInterval(daysSinceFriday) * 86_400)
        let priorFriday = utcCal.date(byAdding: .day, value: -7, to: mostRecentFriday)
            ?? mostRecentFriday.addingTimeInterval(-7 * 86_400)
        let twoWeeksAgoFriday = utcCal.date(byAdding: .day, value: -14, to: mostRecentFriday)
            ?? mostRecentFriday.addingTimeInterval(-14 * 86_400)

        let candidates = [mostRecentFriday, priorFriday, twoWeeksAgoFriday].map {
            publicationDate(forFridayUTC: $0)
        }
        for candidate in candidates where candidate <= now {
            return candidate
        }
        return candidates.last ?? now
    }

    /// Derives tracked Disaggregated (`72hh-3qpy`) and Traders in Financial Futures (`gpe5-46if`)
    /// contract codes dynamically from `WatchlistDefaults.assets` so newly added contracts
    /// (e.g. CME Ether `146021`, CME Bitcoin `133741`) are automatically fetched without hardcoded lists.
    public static func trackedContractCodes(
        from assets: [AssetDescriptor] = WatchlistDefaults.assets
    ) -> (disaggregated: [String], tff: [String]) {
        var disagg: Set<String> = []
        var tff: Set<String> = []
        for asset in assets {
            guard let rawCode = asset.cftcContractCode?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawCode.isEmpty
            else { continue }
            if asset.cftcDataset == CFTCDatasetKind.disaggregatedFuturesOnly.rawValue
                || (asset.cftcDataset == nil && asset.marketClass == .metals) {
                disagg.insert(rawCode)
            } else {
                tff.insert(rawCode)
            }
        }
        return (disagg.sorted(), tff.sorted())
    }

    private func ensureDiskCacheLoaded() {
        guard !didLoadDiskCache else { return }
        didLoadDiskCache = true
        if let disk = Self.loadDiskCache(from: self.cacheURL) {
            self.memoryCache = disk.recordsByContract
            self.lastFetchedAt = disk.fetchedAt
            self.lastDisaggFetchedAt = disk.disaggFetchedAt
            self.lastTFFFetchedAt = disk.tffFetchedAt
        }
    }

    public func records(for contractCode: String, forceRefresh: Bool = false) async throws -> [CFTCCOTRecord] {
        ensureDiskCacheLoaded()
        let now = nowProvider()
        let releaseBoundary = Self.latestReleaseBoundary(asOf: now)

        if !forceRefresh,
           let negExpiry = unknownCodeExpiresAt[contractCode],
           now < negExpiry,
           memoryCache[contractCode] == nil {
            return []
        }

        let tracked = Self.trackedContractCodes()
        let isDisaggCode = tracked.disaggregated.contains(contractCode)
        let isTFFCode = tracked.tff.contains(contractCode)

        let relevantFetchedAt: Date?
        if isDisaggCode && !isTFFCode {
            relevantFetchedAt = lastDisaggFetchedAt
        } else if isTFFCode && !isDisaggCode {
            relevantFetchedAt = lastTFFFetchedAt
        } else if let d = lastDisaggFetchedAt, let t = lastTFFFetchedAt {
            relevantFetchedAt = min(d, t)
        } else {
            relevantFetchedAt = nil
        }

        let isStaleAgainstRelease: Bool
        if let fetched = relevantFetchedAt {
            isStaleAgainstRelease = fetched < releaseBoundary
        } else {
            isStaleAgainstRelease = true
        }

        let shouldRefresh = forceRefresh || memoryCache[contractCode] == nil || isStaleAgainstRelease
        if shouldRefresh {
            let extraCode: String? = (isDisaggCode || isTFFCode) ? nil : contractCode
            let status = try await refreshAllTrackedContracts(extraTFFCode: extraCode)
            let owningDatasetSucceeded: Bool
            if isDisaggCode && !isTFFCode {
                owningDatasetSucceeded = status.disaggSucceeded
            } else if isTFFCode && !isDisaggCode {
                owningDatasetSucceeded = status.tffSucceeded
            } else {
                owningDatasetSucceeded = isDisaggCode
                    ? (status.disaggSucceeded && status.tffSucceeded)
                    : status.tffSucceeded
            }

            if memoryCache[contractCode] != nil {
                unknownCodeExpiresAt.removeValue(forKey: contractCode)
            } else if owningDatasetSucceeded {
                // Only negative-cache when the owning dataset actually succeeded without error
                unknownCodeExpiresAt[contractCode] = now.addingTimeInterval(Self.unknownCodeNegativeCacheTTLSeconds)
            }
        }
        return memoryCache[contractCode] ?? []
    }

    public func refreshAllTrackedContracts() async throws {
        _ = try await refreshAllTrackedContracts(extraTFFCode: nil)
    }

    @discardableResult
    private func refreshAllTrackedContracts(extraTFFCode: String?) async throws -> (disaggSucceeded: Bool, tffSucceeded: Bool) {
        let tracked = Self.trackedContractCodes()
        let disaggCodes = tracked.disaggregated
        var tffCodes = tracked.tff
        if let extra = extraTFFCode, !extra.isEmpty, !tffCodes.contains(extra), !disaggCodes.contains(extra) {
            tffCodes.append(extra)
        }

        async let disaggTask = fetchBatch(dataset: .disaggregatedFuturesOnly, contractCodes: disaggCodes)
        async let tffTask = fetchBatch(dataset: .tradersInFinancialFutures, contractCodes: tffCodes)

        ensureDiskCacheLoaded()
        var disagg: [CFTCCOTRecord] = []
        var tff: [CFTCCOTRecord] = []
        var disaggSucceeded = false
        var tffSucceeded = false
        var firstError: Error? = nil
        do {
            disagg = try await disaggTask
            disaggSucceeded = true
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw urlErr
        } catch {
            firstError = error
        }
        do {
            tff = try await tffTask
            tffSucceeded = true
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw urlErr
        } catch {
            if firstError == nil { firstError = error }
        }

        if !disaggSucceeded && !tffSucceeded {
            if let firstError { throw firstError }
            return (false, false)
        }

        var grouped: [String: [CFTCCOTRecord]] = memoryCache
        for rec in (disagg + tff) {
            grouped[rec.contractCode, default: []].append(rec)
        }
        for (k, v) in grouped {
            var uniqueByDate: [TimeInterval: CFTCCOTRecord] = [:]
            for r in v { uniqueByDate[r.reportDateEpochSeconds] = r }
            grouped[k] = uniqueByDate.values.sorted { $0.reportDateEpochSeconds < $1.reportDateEpochSeconds }
        }

        let fetchedNow = nowProvider()
        self.memoryCache = grouped
        if disaggSucceeded {
            self.lastDisaggFetchedAt = fetchedNow
        }
        if tffSucceeded {
            self.lastTFFFetchedAt = fetchedNow
        }
        let aggregateFetchedAt: Date
        if let d = self.lastDisaggFetchedAt, let t = self.lastTFFFetchedAt {
            aggregateFetchedAt = min(d, t)
        } else {
            aggregateFetchedAt = self.lastDisaggFetchedAt ?? self.lastTFFFetchedAt ?? fetchedNow
        }
        self.lastFetchedAt = aggregateFetchedAt
        Self.saveDiskCache(
            DiskCache(
                fetchedAt: aggregateFetchedAt,
                disaggFetchedAt: self.lastDisaggFetchedAt,
                tffFetchedAt: self.lastTFFFetchedAt,
                recordsByContract: grouped
            ),
            to: cacheURL
        )
        return (disaggSucceeded, tffSucceeded)
    }

    private func fetchBatch(dataset: CFTCDatasetKind, contractCodes: [String]) async throws -> [CFTCCOTRecord] {
        guard !contractCodes.isEmpty else { return [] }
        let quoted = contractCodes.map { "'\($0)'" }.joined(separator: ",")
        var comps = URLComponents(string: "https://publicreporting.cftc.gov/resource/\(dataset.rawValue).json")!
        comps.queryItems = [
            URLQueryItem(name: "$where", value: "cftc_contract_market_code in(\(quoted))"),
            URLQueryItem(name: "$order", value: "report_date_as_yyyy_mm_dd DESC"),
            URLQueryItem(name: "$limit", value: "\(contractCodes.count * 60)")
        ]
        guard let url = comps.url else { throw NetworkAdapterError.invalidURL("CFTC") }

        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        return try Self.parseSocrataJSON(data: res.data, dataset: dataset)
    }

    public static func parseSocrataJSON(data: Data, dataset: CFTCDatasetKind) throws -> [CFTCCOTRecord] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw NetworkAdapterError.decodingFailed("CFTC Socrata JSON is not array")
        }

        let utcCal = MarketHolidayCalendar.utcCalendar
        var out: [CFTCCOTRecord] = []
        for row in rows {
            guard let code = row["cftc_contract_market_code"] as? String,
                  let dateRaw = row["report_date_as_yyyy_mm_dd"] as? String,
                  let date = PositioningDateParserPool.shared.parseDay(String(dateRaw.prefix(10)))
            else { continue }

            let name = (row["market_and_exchange_names"] as? String) ?? code
            guard let oi = flexibleDouble(row["open_interest_all"]), oi.isFinite, oi > 0 else { continue }
            let nonReptLong = max(0.0, flexibleDouble(row["nonrept_positions_long_all"]) ?? 0)
            let nonReptShort = max(0.0, flexibleDouble(row["nonrept_positions_short_all"]) ?? 0)

            let instLong: Double
            let instShort: Double
            switch dataset {
            case .disaggregatedFuturesOnly:
                instLong = flexibleDouble(row["m_money_positions_long_all"]) ?? 0
                instShort = flexibleDouble(row["m_money_positions_short_all"]) ?? 0
            case .tradersInFinancialFutures:
                let amL = flexibleDouble(row["asset_mgr_positions_long"]) ?? flexibleDouble(row["asset_mgr_positions_long_all"]) ?? 0
                let amS = flexibleDouble(row["asset_mgr_positions_short"]) ?? flexibleDouble(row["asset_mgr_positions_short_all"]) ?? 0
                let lmL = flexibleDouble(row["lev_money_positions_long"]) ?? flexibleDouble(row["lev_money_positions_long_all"]) ?? 0
                let lmS = flexibleDouble(row["lev_money_positions_short"]) ?? flexibleDouble(row["lev_money_positions_short_all"]) ?? 0
                instLong = amL + lmL
                instShort = amS + lmS
            }

            let reportEpoch = date.timeIntervalSince1970
            // Official CFTC publication is Friday 15:30 ET (~20:30 UTC), or next non-holiday weekday 20:30 UTC
            // when Friday is a US federal or market holiday (including Veterans Day & NYSE full closes).
            var candidate = utcCal.date(byAdding: .day, value: 2, to: date) ?? date.addingTimeInterval(2 * 86_400)
            while utcCal.component(.weekday, from: candidate) != 6 { // 6 == Friday
                candidate = utcCal.date(byAdding: .day, value: 1, to: candidate) ?? candidate.addingTimeInterval(86_400)
            }
            let fridayReleaseEpoch = publicationDate(forFridayUTC: utcCal.startOfDay(for: candidate)).timeIntervalSince1970

            out.append(CFTCCOTRecord(
                contractCode: code,
                marketName: name,
                dataset: dataset,
                reportDateEpochSeconds: reportEpoch,
                publishedAtEpochSeconds: fridayReleaseEpoch,
                openInterest: oi,
                institutionalLong: instLong,
                institutionalShort: instShort,
                nonReportableLong: nonReptLong,
                nonReportableShort: nonReptShort
            ))
        }
        return out
    }

    private static func flexibleDouble(_ any: Any?) -> Double? {
        guard let any else { return nil }
        if CFGetTypeID(any as AnyObject) == CFBooleanGetTypeID() { return nil }
        if let d = any as? Double { return d.isFinite ? d : nil }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String {
            let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "")
            guard let v = Double(cleaned), v.isFinite else { return nil }
            return v
        }
        return nil
    }

    private struct DiskCache: Codable {
        let fetchedAt: Date
        let disaggFetchedAt: Date?
        let tffFetchedAt: Date?
        let recordsByContract: [String: [CFTCCOTRecord]]

        enum CodingKeys: String, CodingKey {
            case fetchedAt
            case disaggFetchedAt
            case tffFetchedAt
            case recordsByContract
        }

        init(
            fetchedAt: Date,
            disaggFetchedAt: Date?,
            tffFetchedAt: Date?,
            recordsByContract: [String: [CFTCCOTRecord]]
        ) {
            self.fetchedAt = fetchedAt
            self.disaggFetchedAt = disaggFetchedAt
            self.tffFetchedAt = tffFetchedAt
            self.recordsByContract = recordsByContract
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let legacyFetchedAt = try c.decode(Date.self, forKey: .fetchedAt)
            self.fetchedAt = legacyFetchedAt
            let hasDisaggKey = c.contains(.disaggFetchedAt)
            let hasTFFKey = c.contains(.tffFetchedAt)
            if hasDisaggKey || hasTFFKey {
                self.disaggFetchedAt = try c.decodeIfPresent(Date.self, forKey: .disaggFetchedAt)
                self.tffFetchedAt = try c.decodeIfPresent(Date.self, forKey: .tffFetchedAt)
            } else {
                // Backward-compatible decode of legacy cache files written before per-dataset timestamps
                self.disaggFetchedAt = legacyFetchedAt
                self.tffFetchedAt = legacyFetchedAt
            }
            self.recordsByContract = try c.decode([String: [CFTCCOTRecord]].self, forKey: .recordsByContract)
        }
    }

    private static func loadDiskCache(from url: URL) -> DiskCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DiskCache.self, from: data)
    }

    private static func saveDiskCache(_ cache: DiskCache, to url: URL) {
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
