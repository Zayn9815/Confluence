import Foundation

public enum TrapDirection: String, Codable, Sendable, Equatable {
    /// Retail trapped LONG (bull trap) -> institutional play is SHORT.
    case bullTrap = "BULL TRAP"
    /// Retail trapped SHORT (bear trap) -> institutional play is LONG.
    case bearTrap = "BEAR TRAP"

    public var institutionalDirection: TradeDirection {
        switch self {
        case .bullTrap: return .short
        case .bearTrap: return .long
        }
    }

    public var trappedRetailDirection: TradeDirection {
        switch self {
        case .bullTrap: return .long
        case .bearTrap: return .short
        }
    }
}

public enum TrapLifecycleState: String, Codable, Sendable, Equatable {
    /// Formed on the current newly-closed trigger bar.
    case trigger
    /// Confirmed active trap level; horizontal zone extends forward until price returns or invalidates.
    case active
    /// Price retested the trap level without closing through it (disposition breakeven wall activated).
    case returned
    /// Invalidated ONLY when a subsequent closed candle CLOSES strictly through the trap level (or lifetime expires).
    case invalid
}

public enum TrapTriggerKind: String, Codable, Sendable, Equatable {
    case oslerRoundNumberSweep = "Osler Round-Number Sweep"
    case liquiditySwingSweep = "Liquidity Swing Sweep"
    case attentionFOMOSpike = "Attention FOMO Spike"
    case postNewsWhipsawTrap = "News Whipsaw Trap"
}

public struct BehavioralTrap: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let symbol: String
    public let direction: TrapDirection
    public let triggerKind: TrapTriggerKind
    public let level: Double
    public let extremePrice: Double
    public let triggerBarIndex: Int
    public let triggerEpochSeconds: TimeInterval
    public let state: TrapLifecycleState
    public let returnedAtBarIndex: Int?
    public let invalidatedAtBarIndex: Int?
    public let expiresAtEpochSeconds: TimeInterval
    public let pierceATRMultiple: Double
    public let rvolMultiple: Double?
    public let detail: String
    public let computedScore: Double?
    public let alignedPillarCount: Int?
    /// Exact UTC close timestamp of the retest candle that transitioned this trap to `.returned`
    /// (timestamp anchor eliminating raw scan-array index drift across 48-bar and 5,000-bar charts).
    public let returnedAtEpochSeconds: TimeInterval?

    public init(
        id: String,
        symbol: String,
        direction: TrapDirection,
        triggerKind: TrapTriggerKind,
        level: Double,
        extremePrice: Double,
        triggerBarIndex: Int,
        triggerEpochSeconds: TimeInterval,
        state: TrapLifecycleState,
        returnedAtBarIndex: Int? = nil,
        invalidatedAtBarIndex: Int? = nil,
        expiresAtEpochSeconds: TimeInterval,
        pierceATRMultiple: Double,
        rvolMultiple: Double? = nil,
        detail: String,
        computedScore: Double? = nil,
        alignedPillarCount: Int? = nil,
        returnedAtEpochSeconds: TimeInterval? = nil
    ) {
        self.id = id
        self.symbol = symbol
        self.direction = direction
        self.triggerKind = triggerKind
        self.level = level
        self.extremePrice = extremePrice
        self.triggerBarIndex = triggerBarIndex
        self.triggerEpochSeconds = triggerEpochSeconds
        self.state = state
        self.returnedAtBarIndex = returnedAtBarIndex
        self.invalidatedAtBarIndex = invalidatedAtBarIndex
        self.expiresAtEpochSeconds = expiresAtEpochSeconds
        self.pierceATRMultiple = pierceATRMultiple
        self.rvolMultiple = rvolMultiple
        self.detail = detail
        self.computedScore = computedScore
        self.alignedPillarCount = alignedPillarCount
        self.returnedAtEpochSeconds = returnedAtEpochSeconds
    }

    enum CodingKeys: String, CodingKey {
        case id, symbol, direction, triggerKind, level, extremePrice
        case triggerBarIndex, triggerEpochSeconds, state
        case returnedAtBarIndex, invalidatedAtBarIndex, expiresAtEpochSeconds
        case pierceATRMultiple, rvolMultiple, detail
        case computedScore, alignedPillarCount, returnedAtEpochSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        symbol = try c.decode(String.self, forKey: .symbol)
        direction = try c.decode(TrapDirection.self, forKey: .direction)
        triggerKind = try c.decode(TrapTriggerKind.self, forKey: .triggerKind)
        level = try c.decode(Double.self, forKey: .level)
        extremePrice = try c.decode(Double.self, forKey: .extremePrice)
        triggerBarIndex = try c.decode(Int.self, forKey: .triggerBarIndex)
        triggerEpochSeconds = try c.decode(TimeInterval.self, forKey: .triggerEpochSeconds)
        state = try c.decode(TrapLifecycleState.self, forKey: .state)
        returnedAtBarIndex = try c.decodeIfPresent(Int.self, forKey: .returnedAtBarIndex)
        invalidatedAtBarIndex = try c.decodeIfPresent(Int.self, forKey: .invalidatedAtBarIndex)
        expiresAtEpochSeconds = try c.decode(TimeInterval.self, forKey: .expiresAtEpochSeconds)
        pierceATRMultiple = try c.decode(Double.self, forKey: .pierceATRMultiple)
        rvolMultiple = try c.decodeIfPresent(Double.self, forKey: .rvolMultiple)
        detail = try c.decode(String.self, forKey: .detail)
        computedScore = try c.decodeIfPresent(Double.self, forKey: .computedScore)
        alignedPillarCount = try c.decodeIfPresent(Int.self, forKey: .alignedPillarCount)
        returnedAtEpochSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .returnedAtEpochSeconds)
    }

    public func withScore(_ score: Double, alignedPillarCount: Int) -> BehavioralTrap {
        BehavioralTrap(
            id: id,
            symbol: symbol,
            direction: direction,
            triggerKind: triggerKind,
            level: level,
            extremePrice: extremePrice,
            triggerBarIndex: triggerBarIndex,
            triggerEpochSeconds: triggerEpochSeconds,
            state: state,
            returnedAtBarIndex: returnedAtBarIndex,
            invalidatedAtBarIndex: invalidatedAtBarIndex,
            expiresAtEpochSeconds: expiresAtEpochSeconds,
            pierceATRMultiple: pierceATRMultiple,
            rvolMultiple: rvolMultiple,
            detail: detail,
            computedScore: score,
            alignedPillarCount: alignedPillarCount,
            returnedAtEpochSeconds: returnedAtEpochSeconds
        )
    }

    public var isActionable: Bool {
        state == .trigger || state == .active || state == .returned
    }
}
