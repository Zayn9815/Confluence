import Foundation
import Network
import os

/// Thread-safe network reachability monitor wrapping `NWPathMonitor` for instant offline scan preflight
/// and in-flight `-1009` / `-1005` circuit breaking so offline scans exit in `< 0.1s` with 1 `WARN` log.
public final class NetworkReachabilityMonitor: Sendable {
    private let monitor: NWPathMonitor
    private let queue: DispatchQueue
    private let stateLock = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    public init() {
        let m = NWPathMonitor()
        let q = DispatchQueue(label: "com.bilal.confluence.reachability", qos: .utility)
        self.monitor = m
        self.queue = q
        m.pathUpdateHandler = { [weak self] path in
            self?.stateLock.withLock { $0 = (path.status == .satisfied) }
        }
        m.start(queue: q)
    }

    deinit {
        monitor.cancel()
    }

    /// Returns `false` only when `NWPathMonitor` has definitively reported `.unsatisfied` / offline.
    /// Before the first path callback arrives (e.g. cold launch / unit test), returns `true` so scans never falsely abort.
    public var isOnline: Bool {
        stateLock.withLock { $0 ?? true }
    }

    /// True for transport-level offline / connection-lost errors (`-1009`, `-1005`, `-1020`),
    /// detected strictly via structured `URLError` / `NSURLErrorDomain` / `NetworkAdapterError` metadata
    /// so non-English iOS locales behave identically to English.
    public static func isOfflineError(_ error: Error) -> Bool {
        isOfflineError(error, depth: 0)
    }

    private static func isOfflineError(_ error: Error, depth: Int) -> Bool {
        guard depth <= 4 else { return false }
        if let urlErr = error as? URLError {
            return isOfflineURLErrorCode(urlErr.code.rawValue)
        }
        if let netErr = error as? NetworkAdapterError {
            switch netErr {
            case .transportOffline:
                return true
            case .allProvidersFailed(let reasons, let isOffline):
                if isOffline { return true }
                // Structured ASCII URLError code fallback (locale-independent; never matches localized prose).
                return !reasons.isEmpty && reasons.allSatisfy(hasStructuredOfflineCode)
            default:
                return false
            }
        }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            return isOfflineURLErrorCode(nsErr.code)
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? Error {
            return isOfflineError(underlying, depth: depth + 1)
        }
        return false
    }

    private static func isOfflineURLErrorCode(_ code: Int) -> Bool {
        code == NSURLErrorNotConnectedToInternet
            || code == NSURLErrorNetworkConnectionLost
            || code == NSURLErrorDataNotAllowed
    }

    private static func hasStructuredOfflineCode(_ reason: String) -> Bool {
        reason.contains("URLError(\(NSURLErrorNotConnectedToInternet))")
            || reason.contains("URLError(\(NSURLErrorNetworkConnectionLost))")
            || reason.contains("URLError(\(NSURLErrorDataNotAllowed))")
    }
}
