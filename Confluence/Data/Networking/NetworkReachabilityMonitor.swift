import Foundation
import Network
import os

public struct NetworkPathProfile: Sendable, Equatable {
    public let isOnline: Bool
    public let isConstrained: Bool
    public let isExpensive: Bool
    public let usesWiFiOrWired: Bool

    public init(
        isOnline: Bool = true,
        isConstrained: Bool = false,
        isExpensive: Bool = false,
        usesWiFiOrWired: Bool = true
    ) {
        self.isOnline = isOnline
        self.isConstrained = isConstrained
        self.isExpensive = isExpensive
        self.usesWiFiOrWired = usesWiFiOrWired
    }
}

/// Thread-safe network reachability monitor wrapping `NWPathMonitor` for instant offline scan preflight,
/// adaptive concurrency path profiling, and in-flight `-1009` / `-1005` circuit breaking so offline scans exit in `< 0.1s`.
public final class NetworkReachabilityMonitor: Sendable {
    private let monitor: NWPathMonitor
    private let queue: DispatchQueue
    private let stateLock = OSAllocatedUnfairLock<NetworkPathProfile?>(initialState: nil)
    private let onNetworkRestoredLock = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public init() {
        let m = NWPathMonitor()
        let q = DispatchQueue(label: "com.bilal.confluence.reachability", qos: .utility)
        self.monitor = m
        self.queue = q
        m.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let nextProfile = NetworkPathProfile(
                isOnline: path.status == .satisfied,
                isConstrained: path.isConstrained,
                isExpensive: path.isExpensive,
                usesWiFiOrWired: path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            )
            let transitionedOfflineToOnline = self.stateLock.withLock { current -> Bool in
                let wasOffline = (current?.isOnline == false)
                current = nextProfile
                return wasOffline && nextProfile.isOnline
            }
            if transitionedOfflineToOnline {
                let handler = self.onNetworkRestoredLock.withLock { $0 }
                handler?()
            }
        }
        m.start(queue: q)
    }

    deinit {
        monitor.cancel()
    }

    public func setOnNetworkRestored(_ handler: (@Sendable () -> Void)?) {
        onNetworkRestoredLock.withLock { $0 = handler }
    }

    /// Returns `false` only when `NWPathMonitor` has definitively reported `.unsatisfied` / offline.
    /// Before the first path callback arrives (e.g. cold launch / unit test), returns `true` so scans never falsely abort.
    public var isOnline: Bool {
        stateLock.withLock { $0?.isOnline ?? true }
    }

    public var currentPathProfile: NetworkPathProfile {
        stateLock.withLock { $0 ?? NetworkPathProfile() }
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
