import Foundation

/// A single deterministic, display-only risk warning explaining how a passing signal could fail.
public struct SignalBackfireWarning: Codable, Sendable, Equatable, Identifiable {
    public enum Severity: String, Codable, Sendable, Equatable {
        case high
        case medium
        case info
    }

    public let id: String
    public let title: String
    public let detail: String
    public let severity: Severity

    public init(id: String, title: String, detail: String, severity: Severity) {
        self.id = id
        self.title = title
        self.detail = detail
        self.severity = severity
    }
}

/// Strictly display-only "Why This Could Backfire" critique for passing signals.
/// NEVER mutates signal category, tier, score, levels, or risk gates.
public struct SignalBackfireReport: Codable, Sendable, Equatable {
    public let warnings: [SignalBackfireWarning]
    public let aiCounterCase: String?

    public init(warnings: [SignalBackfireWarning], aiCounterCase: String? = nil) {
        self.warnings = warnings
        self.aiCounterCase = aiCounterCase
    }
}

/// Pure deterministic builder extracting real failure modes from a passing `TradeSignal`.
public enum SignalBackfireAnalyzer {
    public static func build(
        for signal: TradeSignal,
        correlationWarnings: [CorrelationPairWarning] = [],
        aiCounterCaseOverride: String? = nil
    ) -> SignalBackfireReport {
        var warnings: [SignalBackfireWarning] = []

        if signal.htfBias != .neutral && signal.htfBias != signal.direction {
            warnings.append(SignalBackfireWarning(
                id: "counter_htf",
                title: "Counter-\(signal.htfTimeframe.displayLabel) Trend",
                detail: "Higher-timeframe bias on \(signal.htfTimeframe.displayLabel) leans \(signal.htfBias.rawValue.uppercased()) against this \(signal.direction.rawValue.uppercased()) setup.",
                severity: .high
            ))
        }

        if signal.regime == .highVol {
            warnings.append(SignalBackfireWarning(
                id: "high_vol_regime",
                title: "Elevated Volatility Regime",
                detail: "ATR expansion raises wick-out and slippage risk around the entry zone and stop.",
                severity: .high
            ))
        } else if signal.regime == .meanReverting {
            warnings.append(SignalBackfireWarning(
                id: "chop_regime",
                title: "Range / Mean-Reverting Chop",
                detail: "Market is rotating rather than trending; breakout follow-through frequently fades back into range.",
                severity: .medium
            ))
        }

        if signal.killzone == .offSession || signal.killzone == .usLunch {
            warnings.append(SignalBackfireWarning(
                id: "thin_session",
                title: "Thinner Session Liquidity (\(signal.killzone.displayName))",
                detail: "Lower participation outside primary London/NY killzones increases fakeout and spread risk.",
                severity: .medium
            ))
        }

        if signal.psychologyReport.macroAlignsWithSetup == false {
            let label = signal.psychologyReport.macroPositioningLabel ?? "Weekly macro positioning"
            warnings.append(SignalBackfireWarning(
                id: "macro_divergence",
                title: "Opposing Macro Positioning",
                detail: "\(label) leans against this direction; expect heavier resistance on rallies/bounces.",
                severity: .medium
            ))
        }

        if let preNews = signal.preNewsBadge, !preNews.isEmpty {
            warnings.append(SignalBackfireWarning(
                id: "pre_news",
                title: "Scheduled Macro Catalyst Ahead",
                detail: "\(preNews) — headline volatility can jump stop levels before structure plays out.",
                severity: .high
            ))
        } else if let postNews = signal.postNewsCatalystBadge, !postNews.isEmpty {
            warnings.append(SignalBackfireWarning(
                id: "post_news",
                title: "Post-News Catalyst Sensitivity",
                detail: "\(postNews) — secondary re-pricing sweeps are common after major releases.",
                severity: .info
            ))
        }

        if signal.marketClass == .crypto {
            let summary = signal.orderFlowSummary
            if summary?.confirmedWallBlocksTP1 == true {
                warnings.append(SignalBackfireWarning(
                    id: "orderflow_caution",
                    title: "Confirmed Liquidity Wall Ahead of TP1",
                    detail: "A confirmed resting order-book wall sits between entry and TP1, raising front-run/rejection risk.",
                    severity: .high
                ))
            } else if signal.orderFlowStatus == "conflicting" || summary?.alignment == "conflicting" {
                let tags = [summary?.divergenceTag, summary?.absorptionTag]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let detail = tags.isEmpty
                    ? "Short-term book/CVD flow leans against setup direction."
                    : "Short-term book/CVD flow leans against setup direction (\(tags.joined(separator: ", ")))."
                warnings.append(SignalBackfireWarning(
                    id: "orderflow_conflict",
                    title: "Opposing Order Flow",
                    detail: detail,
                    severity: .high
                ))
            }
        }

        if !correlationWarnings.isEmpty {
            let peers = correlationWarnings.prefix(3).map(\.otherSymbol).joined(separator: ", ")
            warnings.append(SignalBackfireWarning(
                id: "correlated_exposure",
                title: "Correlated Exposure Overlap",
                detail: "Moves closely with active setup(s) on \(peers); taking both multiplies effective risk.",
                severity: .medium
            ))
        }

        if signal.isMarketClosedSnapshot {
            warnings.append(SignalBackfireWarning(
                id: "market_closed",
                title: "Market Closed Snapshot",
                detail: signal.marketClosedReason ?? "Re-open gaps can bypass the entry zone or stop loss.",
                severity: .high
            ))
        }

        if let lv = signal.levels {
            let wideThreshold = (signal.marketClass == .crypto || signal.marketClass == .stocks) ? 2.4 : 1.2
            if lv.riskPercent >= wideThreshold {
                warnings.append(SignalBackfireWarning(
                    id: "wide_stop",
                    title: "Wide Stop Distance (\(String(format: "%.2f%%", lv.riskPercent)))",
                    detail: "Requires smaller position sizing to stay within your fixed account risk %.",
                    severity: .info
                ))
            }
        }

        if signal.riskState != .safe {
            warnings.append(SignalBackfireWarning(
                id: "risk_state",
                title: "Elevated Risk State (\(signal.riskState.rawValue))",
                detail: "Deterministic risk monitor flags tighter risk budgeting on this bar.",
                severity: .high
            ))
        }

        let resolvedAI: String? = {
            if let ov = aiCounterCaseOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !ov.isEmpty {
                return ov
            }
            if let existing = signal.aiJudgment?.invalidationCheck.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
                return existing
            }
            return nil
        }()

        return SignalBackfireReport(warnings: warnings, aiCounterCase: resolvedAI)
    }
}
