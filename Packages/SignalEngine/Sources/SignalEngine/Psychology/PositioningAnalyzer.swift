import Foundation

public enum PositioningAnalyzer {
    /// Analyzes OKX perpetual funding + UTC-aligned Open Interest (`1Dutc` / `1H` / `4H`)
    /// against price direction to detect Short Squeezes, Long Liquidations, and Retail Funding Crowding.
    public static func analyzeOKX(
        snapshot: OKXDerivativesSnapshot,
        candles: [Candle],
        upTo endIndex: Int? = nil,
        timeframe: Timeframe = .h1,
        isLiveEvaluation: Bool = true
    ) -> PositioningAssessment {
        let lastIdx: Int
        if candles.isEmpty {
            lastIdx = -1
        } else {
            lastIdx = max(0, min(endIndex ?? (candles.count - 1), candles.count - 1))
        }
        let lookbackBars: Int
        switch timeframe {
        case .m1: lookbackBars = 12
        case .m3: lookbackBars = 10
        case .m5: lookbackBars = 9
        case .m15: lookbackBars = 8
        case .m30: lookbackBars = 7
        case .h1: lookbackBars = 6
        case .h4: lookbackBars = 4
        case .d1: lookbackBars = 3
        }
        let lookbackIdx = max(0, lastIdx - lookbackBars)
        let priceChangePct: Double
        if lastIdx > lookbackIdx && candles[lookbackIdx].close.isFinite && candles[lookbackIdx].close > 0 && candles[lastIdx].close.isFinite {
            priceChangePct = ((candles[lastIdx].close - candles[lookbackIdx].close) / candles[lookbackIdx].close) * 100.0
        } else {
            priceChangePct = 0.0
        }

        // Sort OI history ascending and filter causally to <= last candle close
        let cutoff = lastIdx >= 0 ? candles[lastIdx].closeTimeEpochSeconds : snapshot.fetchedAtEpochSeconds
        let causalOI = snapshot.openInterestHistory
            .filter { $0.timestampEpochSeconds <= cutoff && $0.openInterestUSD.isFinite && $0.openInterestUSD > 0 }
            .sorted { $0.timestampEpochSeconds < $1.timestampEpochSeconds }

        var oiChangePct: Double? = nil
        if causalOI.count >= 2, let latestPoint = causalOI.last {
            let targetEarlierTs = (lastIdx >= 0 && lookbackIdx >= 0 && lookbackIdx < candles.count)
                ? candles[lookbackIdx].closeTimeEpochSeconds
                : causalOI[max(0, causalOI.count - 7)].timestampEpochSeconds
            let earlierPoint = causalOI.last(where: { $0.timestampEpochSeconds <= targetEarlierTs })
                ?? causalOI.first
            if let earlier = earlierPoint, earlier.timestampEpochSeconds < latestPoint.timestampEpochSeconds, earlier.openInterestUSD > 0 {
                let pct = ((latestPoint.openInterestUSD - earlier.openInterestUSD) / earlier.openInterestUSD) * 100.0
                if pct.isFinite {
                    oiChangePct = pct
                }
            }
        }

        // Classify Price-vs-OI divergence
        let divergence: PriceOIDivergence
        if let oiPct = oiChangePct {
            if priceChangePct > 0.35 && oiPct < -1.0 {
                divergence = .shortSqueeze
            } else if priceChangePct > 0.35 && oiPct > 1.0 {
                divergence = .freshLongs
            } else if priceChangePct < -0.35 && oiPct > 1.0 {
                divergence = .freshShorts
            } else if priceChangePct < -0.35 && oiPct < -1.0 {
                divergence = .longLiquidation
            } else {
                divergence = .neutral
            }
        } else {
            divergence = .neutral
        }

        // Funding crowding percentile over causal history (strict anti-lookahead in historical evals)
        let causalFundingPoints = snapshot.fundingHistory
            .filter { $0.fundingTimeEpochSeconds <= cutoff }
            .sorted { $0.fundingTimeEpochSeconds < $1.fundingTimeEpochSeconds }
        let causalFunding = causalFundingPoints.compactMap { pt -> Double? in
            let rate = pt.realizedRate ?? pt.fundingRate
            return rate.isFinite ? rate : nil
        }
        let isHistoricalEval = !isLiveEvaluation || (endIndex != nil && lastIdx < candles.count - 1)
        let rawCurrentFunding: Double
        if isHistoricalEval {
            if let latestCausal = causalFundingPoints.last {
                rawCurrentFunding = latestCausal.realizedRate ?? latestCausal.fundingRate
            } else {
                // Strictly prevent leaking future live funding rate into historical replay
                rawCurrentFunding = 0.0
            }
        } else {
            rawCurrentFunding = snapshot.currentFundingRate
        }
        let currentFunding = rawCurrentFunding.isFinite ? rawCurrentFunding : 0.0

        let fundingPercentile: Double?
        if causalFunding.count >= 10 {
            fundingPercentile = percentileRank(value: currentFunding, history: causalFunding)
        } else {
            fundingPercentile = nil
        }

        var badges: [String] = []
        var proDir: TradeDirection = .neutral
        var retailDir: TradeDirection = .neutral

        switch divergence {
        case .shortSqueeze:
            badges.append("Short Squeeze")
            proDir = .long
            retailDir = .short
        case .longLiquidation:
            badges.append("Long Liquidation Flush")
            proDir = .short
            retailDir = .long
        case .freshLongs:
            badges.append("Fresh Longs (OI ↑)")
            proDir = .long
            retailDir = .long
        case .freshShorts:
            badges.append("Fresh Shorts (OI ↑)")
            proDir = .short
            retailDir = .short
        case .neutral:
            break
        }

        // Overcrowded funding override (extreme positive funding = overcrowded retail longs -> contrarian squeeze risk)
        let extremePositiveFunding = currentFunding >= 0.0005 || (currentFunding > 0 && (fundingPercentile ?? 50.0) >= 90.0)
        let extremeNegativeFunding = currentFunding <= -0.0003 || (currentFunding < 0 && (fundingPercentile ?? 50.0) <= 10.0)

        if extremePositiveFunding {
            badges.append("Overcrowded Retail Longs")
            retailDir = .long
            proDir = .short
        } else if extremeNegativeFunding {
            badges.append("Overcrowded Retail Shorts")
            retailDir = .short
            proDir = .long
        }

        let fundingBps = currentFunding * 10_000.0
        let oiStr = oiChangePct.map { String(format: "%+.1f%% OI", $0) } ?? "OI N/A"
        let summary = "OKX \(snapshot.instId): Funding \(String(format: "%+.2f", fundingBps)) bps (\(fundingPercentile.map { "P\(Int($0.rounded()))" } ?? "live")), \(oiStr) -> \(divergence.label)."

        return PositioningAssessment(
            provenance: .okxFundingOI,
            proDirection: proDir,
            retailCrowdDirection: retailDir,
            priceOIDivergence: divergence,
            fundingRate: currentFunding,
            fundingPercentile: fundingPercentile,
            oiChangePercent: oiChangePct,
            summary: summary,
            badges: badges
        )
    }

    /// Analyzes weekly CFTC Commitments of Traders records causally (only using reports whose
    /// Friday 20:30 UTC publication timestamp <= `asOfEpochSeconds`).
    public static func analyzeCFTCCOT(
        records: [CFTCCOTRecord],
        asOfEpochSeconds: TimeInterval
    ) -> PositioningAssessment? {
        let causal = records
            .filter { $0.publishedAtEpochSeconds <= asOfEpochSeconds }
            .sorted { $0.reportDateEpochSeconds < $1.reportDateEpochSeconds }
        guard let latest = causal.last else { return nil }

        let window = Array(causal.suffix(52))
        let instValues = window.map(\.institutionalNetPercentOI).filter(\.isFinite)
        let retailValues = window.map(\.nonReportableNetPercentOI).filter(\.isFinite)

        let instPct = percentileRank(value: latest.institutionalNetPercentOI, history: instValues)
        let retailPct = percentileRank(value: latest.nonReportableNetPercentOI, history: retailValues)

        // CME Japanese Yen futures (097741) are quoted in JPY/USD — inverse of USD/JPY.
        let isInvertedContract = (latest.contractCode == "097741")
        let hasEnoughHistory = window.count >= 4
        let rawProDir: TradeDirection
        if hasEnoughHistory {
            if instPct >= 62.0 || (latest.institutionalNet > 0 && instPct >= 52.0) {
                rawProDir = .long
            } else if instPct <= 38.0 || (latest.institutionalNet < 0 && instPct <= 48.0) {
                rawProDir = .short
            } else {
                rawProDir = .neutral
            }
        } else {
            if latest.institutionalNet > 0 {
                rawProDir = .long
            } else if latest.institutionalNet < 0 {
                rawProDir = .short
            } else {
                rawProDir = .neutral
            }
        }

        let rawRetailDir: TradeDirection
        if retailPct >= 62.0 {
            rawRetailDir = .long
        } else if retailPct <= 38.0 {
            rawRetailDir = .short
        } else {
            rawRetailDir = .neutral
        }

        let proDir: TradeDirection = isInvertedContract ? rawProDir.opposite : rawProDir
        let retailDir: TradeDirection = isInvertedContract ? rawRetailDir.opposite : rawRetailDir
        let effectiveInstPct = isInvertedContract ? (100.0 - instPct) : instPct
        let effectiveRetailPct = isInvertedContract ? (100.0 - retailPct) : retailPct
        let effectiveInstNet = isInvertedContract ? -latest.institutionalNetPercentOI : latest.institutionalNetPercentOI
        let effectiveRetailNet = isInvertedContract ? -latest.nonReportableNetPercentOI : latest.nonReportableNetPercentOI

        var badges: [String] = []
        if proDir != .neutral && retailDir != .neutral && proDir != retailDir {
            badges.append("COT Institutional Divergence")
        }
        if effectiveInstPct >= 80.0 {
            badges.append("Managed Money Net Long Extreme")
        } else if effectiveInstPct <= 20.0 {
            badges.append("Managed Money Net Short Extreme")
        }

        let summary = "CFTC COT (\(latest.contractCode)): Institutional Net \(String(format: "%+.1f%%", effectiveInstNet)) OI (52w P\(Int(effectiveInstPct.rounded()))) vs Non-Reportables \(String(format: "%+.1f%%", effectiveRetailNet)) OI (P\(Int(effectiveRetailPct.rounded())))."

        return PositioningAssessment(
            provenance: .cftcCOT,
            proDirection: proDir,
            retailCrowdDirection: retailDir,
            priceOIDivergence: .neutral,
            cotInstitutionalPercentile: effectiveInstPct,
            cotRetailPercentile: effectiveRetailPct,
            summary: summary,
            badges: badges
        )
    }

    private static func percentileRank(value: Double, history: [Double]) -> Double {
        guard value.isFinite, !history.isEmpty else { return 50.0 }
        let below = history.filter { $0 < value }.count
        let equal = history.filter { $0 == value }.count
        return ((Double(below) + 0.5 * Double(equal)) / Double(history.count)) * 100.0
    }
}
