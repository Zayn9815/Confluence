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

    /// True for transport-level offline / connection-lost URL errors (`-1009`, `-1005`).
    public static func isOfflineError(_ error: Error) -> Bool {
        if let urlErr = error as? URLError {
            return urlErr.code == .notConnectedToInternet || urlErr.code == .networkConnectionLost
        }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            return nsErr.code == NSURLErrorNotConnectedToInternet || nsErr.code == NSURLErrorNetworkConnectionLost
        }
        if case NetworkAdapterError.allProvidersFailed(let reasons) = error {
            return !reasons.isEmpty && reasons.allSatisfy {
                $0.contains("offline") || $0.contains("not connected") || $0.contains("-1009") || $0.contains("-1005")
            }
        }
        return false
    }
}
