import Foundation
import os

public struct HTTPResponseData: Sendable {
    public let data: Data
    public let statusCode: Int
    public let headers: [String: String]
    public let serverDate: Date?
    public let latencyMs: Double
    public let verifiedClockSkewSeconds: TimeInterval?

    public init(
        data: Data,
        statusCode: Int,
        headers: [String: String],
        serverDate: Date?,
        latencyMs: Double,
        verifiedClockSkewSeconds: TimeInterval? = nil
    ) {
        self.data = data
        self.statusCode = statusCode
        self.headers = headers
        self.serverDate = serverDate
        self.latencyMs = latencyMs
        self.verifiedClockSkewSeconds = verifiedClockSkewSeconds
    }

    /// Returns the best available UTC epoch timestamp for intra-adapter closed-bar checks,
    /// rejecting stale/malformed CDN `Age` headers and slow responses, and falling back to
    /// `localNow + fallbackSkewSeconds`.
    public func effectiveServerNowEpochSeconds(
        localNowEpochSeconds: TimeInterval = Date().timeIntervalSince1970,
        fallbackSkewSeconds: TimeInterval = 0.0
    ) -> TimeInterval {
        if let verified = verifiedClockSkewSeconds, verified.isFinite {
            return localNowEpochSeconds + verified
        }
        let rawAge = headers["age"] ?? headers.first(where: { $0.key.lowercased() == "age" })?.value
        if latencyMs.isFinite,
           latencyMs >= 0,
           latencyMs < URLSessionHTTPClient.maxClockSkewLatencyMs,
           let ageSeconds = URLSessionHTTPClient.parseAgeHeaderSeconds(rawAge),
           ageSeconds <= URLSessionHTTPClient.maxClockSkewAgeSeconds,
           let sd = serverDate {
            return sd.timeIntervalSince1970
        }
        let safeFallback = fallbackSkewSeconds.isFinite ? fallbackSkewSeconds : 0.0
        return localNowEpochSeconds + safeFallback
    }
}

public enum NetworkAdapterError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case httpStatus(Int, String)
    case rateLimited(retryAfterSeconds: Double?)
    case decodingFailed(String)
    case htmlRateLimitPage(String)
    case missingAPIKey(String)
    case dailyLimitReached(String)
    case transportOffline(urlErrorCode: Int, detail: String)
    case allProvidersFailed([String], isOffline: Bool = false)

    /// Locale-independent structured offline indicator.
    public var isOfflineTransportError: Bool {
        switch self {
        case .transportOffline:
            return true
        case .allProvidersFailed(_, let isOffline):
            return isOffline
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "Invalid URL: \(url)"
        case .httpStatus(let code, let msg): return "HTTP \(code): \(msg)"
        case .rateLimited(let after): return "Rate limited (retry after \(Int((after ?? 60).rounded()))s)"
        case .decodingFailed(let detail): return "Decode failed: \(detail)"
        case .htmlRateLimitPage(let host): return "\(host) returned HTML rate-limit page"
        case .missingAPIKey(let name): return "Missing optional API key for \(name)"
        case .dailyLimitReached(let name): return "Daily request budget reached for \(name)"
        case .transportOffline(let code, let detail):
            return detail.isEmpty ? "Network offline (URLError(\(code)))" : "\(detail) (URLError(\(code)))"
        case .allProvidersFailed(let errs, _): return "All feeds failed: \(errs.joined(separator: " | "))"
        }
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData
    func estimatedClockSkewSeconds() async -> TimeInterval
}

private final class HTTPDateFormatterPool: @unchecked Sendable {
    static let shared = HTTPDateFormatterPool()

    private let lock = OSAllocatedUnfairLock()
    private let formatters: [DateFormatter]

    private init() {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",   // RFC 9110 IMF-fixdate
            "EEE, d MMM yyyy HH:mm:ss zzz",    // Single-digit day IMF variant
            "EEEE, dd-MMM-yy HH:mm:ss zzz",    // RFC 850
            "EEE MMM d HH:mm:ss yyyy"          // ANSI C asctime()
        ]
        self.formatters = formats.map { fmt in
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = fmt
            return df
        }
    }

    func parse(_ header: String) -> Date? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return lock.withLock {
            for df in formatters {
                if let date = df.date(from: trimmed) {
                    return date
                }
            }
            return nil
        }
    }
}

public actor URLSessionHTTPClient: HTTPTransport {
    public static let authoritativeClockHosts: Set<String> = [
        "okx.com",
        "bybit.com",
        "binance.com",
        "binance.vision",
        "kraken.com",
        "query1.finance.yahoo.com",
        "query2.finance.yahoo.com",
        "biquote.io"
    ]
    public static let maxClockSkewLatencyMs: Double = 5_000.0
    public static let maxClockSkewAgeSeconds: Double = 10.0
    public static let clockSkewMedianWindowSize: Int = 5
    /// Maximum inline retry sleep before surfacing rate-limit / server backoff immediately
    /// instead of clamping long bans (e.g. 60s) to 8s and hammering the upstream endpoint.
    public static let maxInlineRetryWaitSeconds: Double = 8.0

    private let session: URLSession
    private let clock = ContinuousClock()
    private var clockSkewSamples: [TimeInterval] = []
    private var latestClockSkewSeconds: TimeInterval = 0.0

    public init(timeoutSeconds: TimeInterval = 15.0) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds * 1.5
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    public init(session: URLSession) {
        self.session = session
    }

    public func estimatedClockSkewSeconds() async -> TimeInterval {
        latestClockSkewSeconds
    }

    private static func isLowerASCIIAlphaNum(_ byte: UInt8) -> Bool {
        (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
    }

    /// Strict RFC-1035 hostname validator: ASCII-only, <= 253 bytes, non-empty dot-separated labels
    /// matching `[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?` (rejects leading/trailing dots, `..`, whitespace,
    /// `@`, `/`, `:`, control characters, leading/trailing hyphens, and non-ASCII lookalikes).
    internal static func isValidRFC1035Hostname(_ normalizedLowerHost: String) -> Bool {
        guard !normalizedLowerHost.isEmpty,
              normalizedLowerHost.utf8.count <= 253,
              normalizedLowerHost.utf8.allSatisfy({ $0 < 0x80 })
        else { return false }
        let labels = normalizedLowerHost.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        for label in labels {
            let bytes = Array(label.utf8)
            let count = bytes.count
            guard count >= 1 && count <= 63 else { return false }
            guard isLowerASCIIAlphaNum(bytes[0]), isLowerASCIIAlphaNum(bytes[count - 1]) else {
                return false
            }
            for b in bytes {
                guard isLowerASCIIAlphaNum(b) || b == 0x2D else { return false }
            }
        }
        return true
    }

    public static func isAuthoritativeClockHost(_ host: String?) -> Bool {
        guard let host, !host.isEmpty, host.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        var normalized = host.lowercased()
        // Strip AT MOST one trailing FQDN root dot; reject leading dots, `..`, whitespace, or invalid labels.
        if normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        guard isValidRFC1035Hostname(normalized) else { return false }
        for domain in authoritativeClockHosts {
            if normalized == domain || normalized.hasSuffix(".\(domain)") {
                return true
            }
        }
        return false
    }

    public static func parseAgeHeaderSeconds(_ raw: String?) -> Double? {
        guard let raw else { return 0.0 }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Differentiate absent header (`nil -> 0.0`) from malformed present empty/whitespace `Age: ""` (`-> nil`).
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("+"),
              !trimmed.lowercased().hasPrefix("0x")
        else { return nil }
        guard let parsed = Double(trimmed), parsed.isFinite, parsed >= 0.0 else {
            return nil
        }
        return parsed
    }

    /// Parses RFC 9110 `Retry-After` header values supporting both delta-seconds (e.g. `"60"`)
    /// and HTTP-date timestamps (e.g. `"Wed, 21 Oct 2026 07:28:00 GMT"`).
    public static func parseRetryAfterSeconds(_ raw: String?, now: Date = Date()) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.hasPrefix("+"),
           !trimmed.lowercased().hasPrefix("0x"),
           let seconds = Double(trimmed),
           seconds.isFinite,
           seconds >= 0.0 {
            return seconds
        }
        if let retryDate = parseHTTPDate(trimmed) {
            let delta = retryDate.timeIntervalSince(now)
            return delta.isFinite ? max(0.0, delta) : nil
        }
        return nil
    }

    public static func median(of values: [TimeInterval]) -> TimeInterval {
        let finite = values.filter(\.isFinite).sorted()
        guard !finite.isEmpty else { return 0.0 }
        let mid = finite.count / 2
        if finite.count % 2 == 1 {
            return finite[mid]
        }
        return (finite[mid - 1] + finite[mid]) * 0.5
    }

    public static func computeClockSkewSample(
        host: String?,
        statusCode: Int,
        headers: [String: String],
        serverDate: Date?,
        receiveDate: Date,
        latencyMs: Double
    ) -> TimeInterval? {
        guard (200...299).contains(statusCode) else { return nil }
        guard isAuthoritativeClockHost(host) else { return nil }
        guard latencyMs.isFinite, latencyMs >= 0.0, latencyMs < maxClockSkewLatencyMs else { return nil }
        let rawAge = headers["age"] ?? headers.first(where: { $0.key.lowercased() == "age" })?.value
        guard let ageSeconds = parseAgeHeaderSeconds(rawAge), ageSeconds <= maxClockSkewAgeSeconds else {
            return nil
        }
        guard let serverDate else { return nil }
        // RTT midpoint adjustment: server Date header is generated around request midpoint,
        // so server time at local receiveDate is serverDate + (latencySeconds / 2.0).
        let adjustedSkew = serverDate.timeIntervalSince(receiveDate) + (latencyMs / 2_000.0)
        guard adjustedSkew.isFinite else { return nil }
        return adjustedSkew
    }

    private func appendVerifiedClockSkewSample(_ sample: TimeInterval) {
        clockSkewSamples.append(sample)
        if clockSkewSamples.count > Self.clockSkewMedianWindowSize {
            clockSkewSamples.removeFirst(clockSkewSamples.count - Self.clockSkewMedianWindowSize)
        }
        latestClockSkewSeconds = Self.median(of: clockSkewSamples)
    }

    @discardableResult
    public func recordClockSkewSampleIfEligible(
        host: String?,
        statusCode: Int,
        headers: [String: String],
        serverDate: Date?,
        receiveDate: Date = Date(),
        latencyMs: Double
    ) -> Bool {
        guard let sample = Self.computeClockSkewSample(
            host: host,
            statusCode: statusCode,
            headers: headers,
            serverDate: serverDate,
            receiveDate: receiveDate,
            latencyMs: latencyMs
        ) else {
            return false
        }
        appendVerifiedClockSkewSample(sample)
        return true
    }

    public func send(_ request: URLRequest, maxRetries: Int = 2) async throws -> HTTPResponseData {
        var attempt = 0
        var lastError: Error = NetworkAdapterError.httpStatus(0, "No attempt executed")

        while attempt <= maxRetries {
            try Task.checkCancellation()
            let requestStart = clock.now
            do {
                let (data, response) = try await session.data(for: request)
                let receiveDate = Date()
                let elapsed = clock.now - requestStart
                let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let latencyMs = max(0.0, elapsedSeconds * 1_000.0)
                guard let http = response as? HTTPURLResponse else {
                    throw NetworkAdapterError.httpStatus(0, "Non-HTTP response")
                }

                var lowerHeaders: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    lowerHeaders["\(k)".lowercased()] = "\(v)"
                }

                let serverDate = lowerHeaders["date"].flatMap(Self.parseHTTPDate)

                if http.statusCode == 429 || http.statusCode == 503 {
                    let referenceNow = serverDate ?? receiveDate
                    let retryAfter = Self.parseRetryAfterSeconds(lowerHeaders["retry-after"], now: referenceNow)
                    // Respect explicit long server backoff/ban windows instead of clamping 60s bans to 8s
                    // and hammering rate-limited endpoints mid-ban.
                    if let retryAfter, retryAfter > Self.maxInlineRetryWaitSeconds {
                        if http.statusCode == 429 {
                            throw NetworkAdapterError.rateLimited(retryAfterSeconds: retryAfter)
                        }
                        attempt = maxRetries
                        let snippet = SecretRedactor.redact(String(data: data.prefix(160), encoding: .utf8) ?? "")
                        let detail = snippet.isEmpty ? "Retry-After \(Int(ceil(retryAfter)))s" : snippet
                        throw NetworkAdapterError.httpStatus(http.statusCode, detail)
                    }
                    if attempt < maxRetries {
                        let candidate = retryAfter ?? pow(2.0, Double(attempt))
                        let backoff = min(max(candidate.isFinite ? candidate : 1.0, 0.1), Self.maxInlineRetryWaitSeconds)
                        try await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                        attempt += 1
                        continue
                    }
                    if http.statusCode == 429 {
                        throw NetworkAdapterError.rateLimited(retryAfterSeconds: retryAfter)
                    }
                    let snippet = SecretRedactor.redact(String(data: data.prefix(160), encoding: .utf8) ?? "")
                    throw NetworkAdapterError.httpStatus(http.statusCode, snippet)
                }

                if !(200...299).contains(http.statusCode) {
                    let snippet = SecretRedactor.redact(String(data: data.prefix(160), encoding: .utf8) ?? "")
                    throw NetworkAdapterError.httpStatus(http.statusCode, snippet)
                }

                let responseHost = http.url?.host ?? request.url?.host
                let verifiedSkew = Self.computeClockSkewSample(
                    host: responseHost,
                    statusCode: http.statusCode,
                    headers: lowerHeaders,
                    serverDate: serverDate,
                    receiveDate: receiveDate,
                    latencyMs: latencyMs
                )
                if let verifiedSkew {
                    appendVerifiedClockSkewSample(verifiedSkew)
                }

                return HTTPResponseData(
                    data: data,
                    statusCode: http.statusCode,
                    headers: lowerHeaders,
                    serverDate: serverDate,
                    latencyMs: latencyMs,
                    verifiedClockSkewSeconds: verifiedSkew
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw urlErr
            } catch let netErr as NetworkAdapterError {
                switch netErr {
                case .rateLimited, .transportOffline, .invalidURL, .missingAPIKey,
                     .dailyLimitReached, .decodingFailed, .htmlRateLimitPage, .allProvidersFailed:
                    throw netErr
                case .httpStatus(let code, _):
                    if (400..<500).contains(code), code != 408, code != 429 {
                        throw netErr
                    }
                }
                lastError = netErr
                if attempt < maxRetries {
                    let backoff = min(pow(2.0, Double(attempt)) * 0.6, 5.0)
                    try await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                    attempt += 1
                    continue
                }
                throw lastError
            } catch {
                if NetworkReachabilityMonitor.isOfflineError(error) {
                    let code: Int
                    if let urlErr = error as? URLError {
                        code = urlErr.code.rawValue
                    } else {
                        let nsErr = error as NSError
                        code = (nsErr.domain == NSURLErrorDomain) ? nsErr.code : NSURLErrorNotConnectedToInternet
                    }
                    throw NetworkAdapterError.transportOffline(
                        urlErrorCode: code,
                        detail: SecretRedactor.redact(error.localizedDescription)
                    )
                }
                lastError = error
                if attempt < maxRetries {
                    let backoff = min(pow(2.0, Double(attempt)) * 0.6, 5.0)
                    try await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                    attempt += 1
                    continue
                }
                throw lastError
            }
        }
        throw lastError
    }

    internal static func parseHTTPDate(_ header: String) -> Date? {
        HTTPDateFormatterPool.shared.parse(header)
    }
}
