import Foundation

public struct CorrelationPairWarning: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(otherSymbol)|\(clusterName ?? "")" }
    public let otherSymbol: String
    public let correlation: Double?
    public let isLiveComputed: Bool
    public let clusterName: String?

    public init(otherSymbol: String, correlation: Double?, isLiveComputed: Bool, clusterName: String?) {
        self.otherSymbol = otherSymbol
        self.correlation = correlation
        self.isLiveComputed = isLiveComputed
        self.clusterName = clusterName
    }

    public var badgeText: String {
        if let rho = correlation, isLiveComputed {
            return "Correlated w/ \(otherSymbol) (ρ \(String(format: "%.2f", rho)))"
        }
        if let cluster = clusterName {
            return "Cluster \(cluster) w/ \(otherSymbol)"
        }
        return "Correlated w/ \(otherSymbol)"
    }
}

public struct ClusterExposure: Codable, Sendable, Equatable, Identifiable {
    public var id: String { clusterName }
    public let clusterName: String
    public let longCount: Int
    public let shortCount: Int
    public let symbols: [String]

    public init(clusterName: String, longCount: Int, shortCount: Int, symbols: [String]) {
        self.clusterName = clusterName
        self.longCount = longCount
        self.shortCount = shortCount
        self.symbols = symbols
    }

    public var totalCount: Int { longCount + shortCount }

    public var summaryBadge: String {
        if clusterName == "USD" {
            if longCount > 0 && shortCount > 0 {
                return "USD: +\(longCount) / -\(shortCount)"
            } else if longCount > 0 {
                return "+USD: \(longCount)"
            } else {
                return "-USD: \(shortCount)"
            }
        }
        if longCount > 0 && shortCount > 0 {
            return "\(clusterName): \(longCount)L / \(shortCount)S"
        } else if longCount > 0 {
            return "\(clusterName): \(longCount) LONG"
        } else {
            return "\(clusterName): \(shortCount) SHORT"
        }
    }
}

public struct NetExposureSummary: Codable, Sendable, Equatable {
    public let exposures: [ClusterExposure]
    public let concentratedClusters: [ClusterExposure]
    public let totalStrongSignals: Int

    public init(exposures: [ClusterExposure], concentratedClusters: [ClusterExposure], totalStrongSignals: Int) {
        self.exposures = exposures
        self.concentratedClusters = concentratedClusters
        self.totalStrongSignals = totalStrongSignals
    }

    public var hasConcentratedRisk: Bool { !concentratedClusters.isEmpty }
}

/// Signed macro-factor exposure descriptor for directional risk clustering.
/// `sign == +1`: going LONG this asset adds positive exposure to `factorName` (e.g., `USD/JPY` -> `+1` on `"USD"`).
/// `sign == -1`: going LONG this asset adds negative exposure to `factorName` (e.g., `EUR/USD`, `XAU/USD` -> `-1` on `"USD"`).
public struct MacroFactorExposure: Codable, Sendable, Equatable, Hashable {
    public let factorName: String
    public let sign: Int

    public init(factorName: String, sign: Int) {
        self.factorName = factorName
        self.sign = sign >= 0 ? 1 : -1
    }
}

/// Pure-Swift rolling Pearson log-return correlation engine across aligned closed candle timestamps
/// (supporting exact alignment plus `<= 0.5 * step` tolerance for `:30` US stock vs `:00` crypto/FX 1H bars)
/// plus signed macro-factor cluster fallbacks (`Crypto-Beta`, `Equity-Beta`, `+USD`/`-USD`).
public enum CorrelationAnalyzer {
    public static let defaultCorrelationThreshold: Double = 0.70
    public static let minimumAlignedReturnBars: Int = 20

    /// Resolves the canonical signed macro-factor exposure for a symbol (`+USD`/`-USD`, `Equity-Beta`, `Crypto-Beta`).
    public static func macroFactor(for symbol: String, marketClass: MarketClass? = nil) -> MacroFactorExposure? {
        let upper = symbol.uppercased()
        switch upper {
        case "BTC/USDT", "ETH/USDT", "SOL/USDT":
            return MacroFactorExposure(factorName: "Crypto-Beta", sign: 1)
        case "US500", "NAS100", "SPY", "QQQ", "AAPL", "NVDA", "MSFT":
            return MacroFactorExposure(factorName: "Equity-Beta", sign: 1)
        case "EUR/USD", "GBP/USD", "AUD/USD", "NZD/USD", "XAU/USD", "XAG/USD":
            return MacroFactorExposure(factorName: "USD", sign: -1)
        case "USD/JPY", "USD/CHF", "USD/CAD", "USD/MXN":
            return MacroFactorExposure(factorName: "USD", sign: 1)
        default:
            break
        }
        if let mc = marketClass {
            switch mc {
            case .crypto:
                return MacroFactorExposure(factorName: "Crypto-Beta", sign: 1)
            case .indices, .stocks:
                return MacroFactorExposure(factorName: "Equity-Beta", sign: 1)
            case .metals:
                return upper.hasSuffix("/USD") || upper.hasSuffix("USD")
                    ? MacroFactorExposure(factorName: "USD", sign: -1)
                    : nil
            case .forex:
                if upper.hasPrefix("USD/") || (upper.hasPrefix("USD") && !upper.hasSuffix("USD")) {
                    return MacroFactorExposure(factorName: "USD", sign: 1)
                }
                if upper.hasSuffix("/USD") || (upper.hasSuffix("USD") && !upper.hasPrefix("USD")) {
                    return MacroFactorExposure(factorName: "USD", sign: -1)
                }
                return nil
            }
        }
        if upper.hasPrefix("USD/") {
            return MacroFactorExposure(factorName: "USD", sign: 1)
        }
        if upper.hasSuffix("/USD") {
            return MacroFactorExposure(factorName: "USD", sign: -1)
        }
        return nil
    }

    /// Static institutional macro-risk cluster mapping used as fallback when overlapping closed bars are unavailable.
    public static func staticCluster(for symbol: String) -> String? {
        guard let factor = macroFactor(for: symbol) else { return nil }
        if factor.factorName == "USD" {
            return factor.sign > 0 ? "+USD" : "-USD"
        }
        return factor.factorName
    }

    /// Computes rolling Pearson correlation (`-1.0...1.0`) of log returns on aligned closed candles.
    /// Prefers exact `openTimeEpochSeconds` alignment; when exact overlap is below `minimumAlignedReturnBars + 1`
    /// (e.g., `1D` US stocks closing 20:00/21:00 UTC vs Crypto/FX closing 24:00 UTC, or `:30`-offset 1H equities vs `:00`-offset Crypto/FX),
    /// aligns pairs on `closeTimeEpochSeconds` within `<= 0.5 * step`.
    public static func rollingPearsonCorrelation(
        seriesA: [Candle],
        seriesB: [Candle],
        maxLookbackBars: Int = 72
    ) -> Double? {
        let closedA = seriesA.filter { $0.isClosed && $0.openTimeEpochSeconds.isFinite && $0.close.isFinite && $0.close > 0 }
        let closedB = seriesB.filter { $0.isClosed && $0.openTimeEpochSeconds.isFinite && $0.close.isFinite && $0.close > 0 }
        guard closedA.count >= minimumAlignedReturnBars + 1,
              closedB.count >= minimumAlignedReturnBars + 1 else {
            return nil
        }

        let mapA = Dictionary(closedA.map { (Int($0.openTimeEpochSeconds.rounded()), $0.close) }, uniquingKeysWith: { _, latest in latest })
        let mapB = Dictionary(closedB.map { (Int($0.openTimeEpochSeconds.rounded()), $0.close) }, uniquingKeysWith: { _, latest in latest })

        func inferStep(from sortedTimestamps: [Int], fallbackBars: [Candle]) -> Int {
            var diffs: [Int] = []
            diffs.reserveCapacity(max(0, sortedTimestamps.count - 1))
            for i in 1..<sortedTimestamps.count {
                let dt = sortedTimestamps[i] - sortedTimestamps[i - 1]
                if dt > 0 { diffs.append(dt) }
            }
            if !diffs.isEmpty {
                diffs.sort()
                return diffs[diffs.count / 2]
            }
            if let bar = fallbackBars.last {
                let d = bar.closeTimeEpochSeconds - bar.openTimeEpochSeconds
                if d.isFinite && d >= 60.0 {
                    return Int(d.rounded())
                }
            }
            return 3_600
        }

        var alignedPairs: [(tA: Int, cA: Double, tB: Int, cB: Double)] = []
        let exactCommon = mapA.keys.filter { mapB[$0] != nil }.sorted()
        if exactCommon.count >= minimumAlignedReturnBars + 1 {
            let recent = Array(exactCommon.suffix(maxLookbackBars + 1))
            alignedPairs.reserveCapacity(recent.count)
            for ts in recent {
                if let cA = mapA[ts], let cB = mapB[ts] {
                    alignedPairs.append((ts, cA, ts, cB))
                }
            }
        } else {
            // Tolerance alignment (`<= 0.5 * step`) on `closeTimeEpochSeconds` for phase-shifted bars:
            // - 1D US stocks (20:00/21:00 UTC close) vs 1D Crypto/FX (24:00 UTC close): diff = 3-4h <= 12h (same trading day!)
            // - 1H :30 US equities (14:30 UTC close) vs 1H :00 Crypto/FX (14:00/15:00 UTC close): diff = 30m <= 30m!
            let closeMapA = Dictionary(
                closedA.compactMap { bar -> (Int, Double)? in
                    guard bar.closeTimeEpochSeconds.isFinite && bar.closeTimeEpochSeconds > 0 else { return nil }
                    return (Int(bar.closeTimeEpochSeconds.rounded()), bar.close)
                },
                uniquingKeysWith: { _, latest in latest }
            )
            let closeMapB = Dictionary(
                closedB.compactMap { bar -> (Int, Double)? in
                    guard bar.closeTimeEpochSeconds.isFinite && bar.closeTimeEpochSeconds > 0 else { return nil }
                    return (Int(bar.closeTimeEpochSeconds.rounded()), bar.close)
                },
                uniquingKeysWith: { _, latest in latest }
            )
            let sortedA = closeMapA.keys.sorted()
            let sortedB = closeMapB.keys.sorted()
            let stepA = inferStep(from: sortedA, fallbackBars: closedA)
            let stepB = inferStep(from: sortedB, fallbackBars: closedB)
            let baseStep = max(60, min(stepA, stepB))
            let tolerance = baseStep / 2

            var matched: [(tA: Int, cA: Double, tB: Int, cB: Double)] = []
            var i = 0
            var j = 0
            while i < sortedA.count && j < sortedB.count {
                let tA = sortedA[i]
                let tB = sortedB[j]
                let diff = abs(tA - tB)
                if diff <= tolerance {
                    // Advance if the next neighbor on either series is strictly closer
                    if i + 1 < sortedA.count && abs(sortedA[i + 1] - tB) < diff {
                        i += 1
                        continue
                    }
                    if j + 1 < sortedB.count && abs(tA - sortedB[j + 1]) < diff {
                        j += 1
                        continue
                    }
                    if let cA = closeMapA[tA], let cB = closeMapB[tB] {
                        matched.append((tA, cA, tB, cB))
                    }
                    i += 1
                    j += 1
                } else if tA < tB {
                    i += 1
                } else {
                    j += 1
                }
            }
            alignedPairs = Array(matched.suffix(maxLookbackBars + 1))
        }

        guard alignedPairs.count >= minimumAlignedReturnBars + 1 else { return nil }

        var steps: [Int] = []
        steps.reserveCapacity(alignedPairs.count - 1)
        for idx in 1..<alignedPairs.count {
            let dt = alignedPairs[idx].tA - alignedPairs[idx - 1].tA
            if dt > 0 { steps.append(dt) }
        }
        steps.sort()
        let medianStep = steps.isEmpty ? Int.max : steps[steps.count / 2]
        let maxAllowedGap = (medianStep <= Int.max / 3) ? (medianStep * 3) : Int.max

        var retA: [Double] = []
        var retB: [Double] = []
        retA.reserveCapacity(alignedPairs.count - 1)
        retB.reserveCapacity(alignedPairs.count - 1)

        for idx in 1..<alignedPairs.count {
            let prev = alignedPairs[idx - 1]
            let curr = alignedPairs[idx]
            let dtA = curr.tA - prev.tA
            let dtB = curr.tB - prev.tB
            guard dtA > 0, dtB > 0, dtA <= maxAllowedGap, dtB <= maxAllowedGap else { continue }
            guard prev.cA > 0, curr.cA > 0, prev.cB > 0, curr.cB > 0 else { continue }
            let la = log(curr.cA / prev.cA)
            let lb = log(curr.cB / prev.cB)
            guard la.isFinite, lb.isFinite else { continue }
            retA.append(la)
            retB.append(lb)
        }

        let n = retA.count
        guard n >= minimumAlignedReturnBars else { return nil }

        let meanA = retA.reduce(0, +) / Double(n)
        let meanB = retB.reduce(0, +) / Double(n)

        var cov = 0.0
        var varA = 0.0
        var varB = 0.0
        for idx in 0..<n {
            let da = retA[idx] - meanA
            let db = retB[idx] - meanB
            cov += da * db
            varA += da * da
            varB += db * db
        }

        let denom = sqrt(varA * varB)
        guard denom.isFinite, denom > 1e-12 else { return nil }
        let rho = cov / denom
        guard rho.isFinite else { return nil }
        return max(-1.0, min(1.0, rho))
    }

    private static func directionalFactorCluster(
        for a: TradeSignal,
        and b: TradeSignal
    ) -> String? {
        guard let fA = macroFactor(for: a.symbol, marketClass: a.marketClass),
              let fB = macroFactor(for: b.symbol, marketClass: b.marketClass),
              fA.factorName == fB.factorName
        else { return nil }
        let dirA = (a.direction == .long) ? 1 : -1
        let dirB = (b.direction == .long) ? 1 : -1
        let signedA = fA.sign * dirA
        let signedB = fB.sign * dirB
        guard signedA == signedB else { return nil }
        if fA.factorName == "USD" {
            return signedA > 0 ? "+USD" : "-USD"
        }
        return fA.factorName
    }

    /// Computes correlation badges for every active Strong signal against other currently active Strong signals.
    public static func analyzeActiveSignals(
        signals: [TradeSignal],
        candlesBySymbol: [String: [Candle]],
        threshold: Double = defaultCorrelationThreshold
    ) -> [String: [CorrelationPairWarning]] {
        let strong = signals.filter { $0.category == .strongSignal && ($0.direction == .long || $0.direction == .short) }
        var result: [String: [CorrelationPairWarning]] = [:]

        for i in 0..<strong.count {
            let a = strong[i]
            var warnings: [CorrelationPairWarning] = []
            for j in 0..<strong.count where i != j {
                let b = strong[j]
                guard a.symbol != b.symbol else { continue }

                let seriesA = candlesBySymbol[a.symbol] ?? a.recentCandles
                let seriesB = candlesBySymbol[b.symbol] ?? b.recentCandles
                if let rho = rollingPearsonCorrelation(seriesA: seriesA, seriesB: seriesB) {
                    // Warn if positively correlated in same direction OR negatively correlated in opposite direction (same underlying bet)
                    let sameDirectionHighPos = (a.direction == b.direction && rho >= threshold)
                    let oppDirectionHighNeg = (a.direction == b.direction.opposite && rho <= -threshold)
                    if sameDirectionHighPos || oppDirectionHighNeg {
                        let clusterTag = directionalFactorCluster(for: a, and: b) ?? staticCluster(for: a.symbol)
                        warnings.append(CorrelationPairWarning(
                            otherSymbol: b.symbol,
                            correlation: rho,
                            isLiveComputed: true,
                            clusterName: clusterTag
                        ))
                    }
                } else if let sharedFactorLabel = directionalFactorCluster(for: a, and: b) {
                    warnings.append(CorrelationPairWarning(
                        otherSymbol: b.symbol,
                        correlation: nil,
                        isLiveComputed: false,
                        clusterName: sharedFactorLabel
                    ))
                }
            }
            if !warnings.isEmpty {
                // Deduplicate by otherSymbol keeping strongest |rho|
                var bestBySym: [String: CorrelationPairWarning] = [:]
                for w in warnings {
                    if let prev = bestBySym[w.otherSymbol] {
                        if abs(w.correlation ?? 0) > abs(prev.correlation ?? 0) {
                            bestBySym[w.otherSymbol] = w
                        }
                    } else {
                        bestBySym[w.otherSymbol] = w
                    }
                }
                result[a.fingerprint] = bestBySym.values.sorted { abs($0.correlation ?? 0) > abs($1.correlation ?? 0) }
            }
        }
        return result
    }

    /// Aggregates active Strong signals by signed macro-factor cluster so stacked exposures
    /// (including inverse pairs such as LONG EUR/USD + SHORT USD/JPY -> stacked `-USD`) are surfaced immediately.
    public static func netExposureSummary(signals: [TradeSignal]) -> NetExposureSummary {
        let strong = signals.filter { $0.category == .strongSignal && ($0.direction == .long || $0.direction == .short) }
        var buckets: [String: (longs: Int, shorts: Int, syms: Set<String>, seenDirectional: Set<String>)] = [:]

        for sig in strong {
            let factor = macroFactor(for: sig.symbol, marketClass: sig.marketClass)
            let cluster = factor?.factorName ?? sig.marketClass.displayName
            let dirSign = (sig.direction == .long) ? 1 : -1
            let effectiveIsLong = ((factor?.sign ?? 1) * dirSign) > 0
            let directionalKey = "\(sig.symbol)|\(effectiveIsLong ? "L" : "S")"

            var entry = buckets[cluster] ?? (0, 0, [], [])
            if entry.seenDirectional.insert(directionalKey).inserted {
                if effectiveIsLong {
                    entry.longs += 1
                } else {
                    entry.shorts += 1
                }
                entry.syms.insert(sig.symbol)
                buckets[cluster] = entry
            }
        }

        let exposures = buckets.map { name, data in
            ClusterExposure(clusterName: name, longCount: data.longs, shortCount: data.shorts, symbols: data.syms.sorted())
        }.sorted {
            if $0.totalCount != $1.totalCount {
                return $0.totalCount > $1.totalCount
            }
            return $0.clusterName < $1.clusterName
        }

        let concentrated = exposures.filter { $0.longCount >= 2 || $0.shortCount >= 2 }
        return NetExposureSummary(exposures: exposures, concentratedClusters: concentrated, totalStrongSignals: strong.count)
    }

    /// Optional portfolio discipline filter: keeps only the highest raw-score Strong signal per correlated cluster/direction.
    public static func filterOnePerCorrelatedCluster(
        signals: [TradeSignal],
        candlesBySymbol: [String: [Candle]],
        threshold: Double = defaultCorrelationThreshold
    ) -> [TradeSignal] {
        let strong = signals.filter { $0.category == .strongSignal }.sorted { $0.confidencePercent > $1.confidencePercent }
        let nonStrong = signals.filter { $0.category != .strongSignal }

        var kept: [TradeSignal] = []
        for candidate in strong {
            let isRedundant = kept.contains { existing in
                let sA = candlesBySymbol[candidate.symbol] ?? candidate.recentCandles
                let sB = candlesBySymbol[existing.symbol] ?? existing.recentCandles
                if let rho = rollingPearsonCorrelation(seriesA: sA, seriesB: sB) {
                    if candidate.direction == existing.direction && rho >= threshold { return true }
                    if candidate.direction == existing.direction.opposite && rho <= -threshold { return true }
                    return false
                }
                if directionalFactorCluster(for: candidate, and: existing) != nil {
                    return true
                }
                return false
            }
            if !isRedundant {
                kept.append(candidate)
            }
        }
        return kept + nonStrong
    }
}
