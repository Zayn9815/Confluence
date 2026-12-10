import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum CloudHTTPError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case httpStatus(Int, String)
    case invalidResponse
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "Invalid URL: \(url)"
        case .httpStatus(let code, let body): return "HTTP \(code): \(body.prefix(160))"
        case .invalidResponse: return "Invalid HTTP response"
        case .decodingFailed(let msg): return "Decode failed: \(msg)"
        }
    }
}

public struct CloudHTTPResponse: Sendable {
    public let data: Data
    public let statusCode: Int
    public let serverDate: Date?
}

/// Cross-platform (Linux + macOS) Swift 6 async HTTP client wrapping URLSession.
public final class CloudHTTPClient: Sendable {
    private let session: URLSession

    public init(timeoutSeconds: TimeInterval = 40) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds + 10
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    public func send(_ request: URLRequest, maxRetries: Int = 1) async throws -> CloudHTTPResponse {
        var attempt = 0
        var lastError: Error = CloudHTTPError.invalidResponse

        while attempt <= maxRetries {
            do {
                let (data, response) = try await performDataTask(request)
                guard let http = response as? HTTPURLResponse else {
                    throw CloudHTTPError.invalidResponse
                }
                let serverDate = parseHTTPDate(http.value(forHTTPHeaderField: "Date"))
                if (200..<300).contains(http.statusCode) {
                    return CloudHTTPResponse(data: data, statusCode: http.statusCode, serverDate: serverDate)
                }
                let body = String(data: data.prefix(240), encoding: .utf8) ?? ""
                let err = CloudHTTPError.httpStatus(http.statusCode, body)
                if (http.statusCode == 429 || http.statusCode >= 500) && attempt < maxRetries {
                    attempt += 1
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
                    continue
                }
                throw err
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
                if attempt < maxRetries {
                    attempt += 1
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 600_000_000)
                    continue
                }
                throw lastError
            }
        }
        throw lastError
    }

    private func performDataTask(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let response else {
                    continuation.resume(throwing: CloudHTTPError.invalidResponse)
                    return
                }
                continuation.resume(returning: (data, response))
            }
            task.resume()
        }
    }

    private func parseHTTPDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return df.date(from: raw)
    }
}
