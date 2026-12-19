import Foundation
import SwiftUI
import SignalEngine

/// Persisted chart rendering engine selection (wired in `ConfluenceChartContainerView` & `FullScreenChartSheet`).
public enum ChartEngineOption: String, Codable, Sendable, CaseIterable, Identifiable {
    case tradingViewWeb = "tradingViewWeb"
    case nativeLevels = "nativeLevels"

    public static let appStorageKey = "com.bilal.confluence.chartEngine"

    public var id: String { rawValue }

    /// Resolves any persisted UserDefaults/JSON raw value safely, migrating removed legacy engines
    /// (`"candleKit"`, `"dgCharts"`, `"swiftTradingView"`, `"lightweightCharts"`, or unknown) cleanly to `.tradingViewWeb`.
    public static func fromStoredRawValue(_ raw: String) -> ChartEngineOption {
        ChartEngineOption(rawValue: raw) ?? .tradingViewWeb
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = Self.fromStoredRawValue(raw)
    }

    /// Plain-English title shown in UI (free of restricted technical acronyms).
    public var displayLabel: String {
        switch self {
        case .tradingViewWeb:
            return "TradingView Full Web"
        case .nativeLevels:
            return "Native Levels & Replay Canvas"
        }
    }

    public var attributionLabel: String {
        switch self {
        case .tradingViewWeb:
            return "TradingView Full Web"
        case .nativeLevels:
            return "Confluence Native Levels Canvas"
        }
    }
}

/// Pure-Swift replay marker replacing removed third-party chart marker types.
public enum ChartReplayMarkerPosition: String, Sendable, Equatable, Codable {
    case aboveBar
    case belowBar
}

public enum ChartReplayMarkerShape: String, Sendable, Equatable, Codable {
    case arrowUp
    case arrowDown
    case circle
    case square
}

/// Semantic classification for Trade Replay chart markers, resolved dynamically from `DesignTheme`
/// so Light Mode, Dark Mode, OLED, Increase Contrast, and Okabe-Ito Color-Blind Safe palettes
/// all maintain WCAG 2.1 AA contrast (>= 4.5:1).
public enum ChartReplayMarkerKind: String, Sendable, Equatable, Codable {
    case entry
    case win
    case loss
    case invalidated
    case neutral

    public func color(in theme: DesignTheme) -> Color {
        switch self {
        case .entry: return theme.accent
        case .win: return theme.positive
        case .loss: return theme.negative
        case .invalidated: return theme.warning
        case .neutral: return theme.surfaceElevated
        }
    }

    public func inkColor(in theme: DesignTheme) -> Color {
        switch self {
        case .entry: return theme.onAccent
        case .win, .loss, .invalidated: return theme.onStatusFill
        case .neutral: return theme.textPrimary
        }
    }

    public func pointerColor(in theme: DesignTheme) -> Color {
        switch self {
        case .neutral: return theme.textSecondary
        default: return color(in: theme)
        }
    }

    public var needsSubtleBorder: Bool {
        self == .neutral
    }
}

public struct ChartReplayMarker: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let timeEpochSeconds: TimeInterval
    public let position: ChartReplayMarkerPosition
    public let shape: ChartReplayMarkerShape
    public let kind: ChartReplayMarkerKind
    public let text: String
    public let size: Double

    public init(
        id: String,
        timeEpochSeconds: TimeInterval,
        position: ChartReplayMarkerPosition,
        shape: ChartReplayMarkerShape,
        kind: ChartReplayMarkerKind,
        text: String,
        size: Double = 1.4
    ) {
        self.id = id
        self.timeEpochSeconds = timeEpochSeconds
        self.position = position
        self.shape = shape
        self.kind = kind
        self.text = text
        self.size = size
    }

    private enum CodingKeys: String, CodingKey {
        case id, timeEpochSeconds, position, shape, kind, text, size
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case colorHex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        timeEpochSeconds = try c.decode(TimeInterval.self, forKey: .timeEpochSeconds)
        position = try c.decode(ChartReplayMarkerPosition.self, forKey: .position)
        shape = try c.decode(ChartReplayMarkerShape.self, forKey: .shape)
        text = try c.decode(String.self, forKey: .text)
        size = (try? c.decodeIfPresent(Double.self, forKey: .size)) ?? 1.4
        if let decodedKind = try? c.decodeIfPresent(ChartReplayMarkerKind.self, forKey: .kind) {
            kind = decodedKind
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let hex = (try? legacy.decodeIfPresent(UInt32.self, forKey: .colorHex)) ?? 0
            switch hex {
            case 0x10B981: kind = .win
            case 0xEF4444: kind = .loss
            case 0xF59E0B: kind = .invalidated
            case 0x9CA7BA: kind = .neutral
            default: kind = .entry
            }
        }
    }
}

/// Lightweight OHLCV snapshot emitted by chart crosshair movement for the top native SwiftUI HUD.
public struct ChartCrosshairReadout: Sendable, Equatable {
    public let epochSeconds: TimeInterval?
    public let open: Double
    public let high: Double
    public let low: Double
    public let close: Double
    public let previousClose: Double?
    public let isForming: Bool

    public init(
        epochSeconds: TimeInterval?,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        previousClose: Double? = nil,
        isForming: Bool = false
    ) {
        self.epochSeconds = epochSeconds
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.previousClose = previousClose
        self.isForming = isForming
    }

    public var isBullish: Bool {
        if abs(close - open) > 1e-12 {
            return close >= open
        }
        if let prev = previousClose, prev.isFinite, prev > 0 {
            return close >= prev
        }
        return close >= open
    }

    public var changePercent: Double? {
        guard close.isFinite else { return nil }
        if open.isFinite, open > 0, abs(close - open) > 1e-12 {
            let pct = ((close - open) / open) * 100.0
            return pct.isFinite ? pct : nil
        }
        if let prev = previousClose, prev.isFinite, prev > 0 {
            let pct = ((close - prev) / prev) * 100.0
            return pct.isFinite ? pct : nil
        }
        guard open.isFinite, open > 0 else { return nil }
        let pct = ((close - open) / open) * 100.0
        return pct.isFinite ? pct : nil
    }
}

/// Unambiguous alias to SignalEngine's `Candle` model for native chart adapters.
public typealias EngineCandle = Candle

/// Shared native chart adapter contract implemented by `SwiftTradingViewAdapterView`.
@MainActor
public protocol ConfluenceChartAdapter: View {
    var candles: [Candle] { get }
    var formingCandle: Candle? { get }
    var overlayModel: ChartSignalOverlayModel { get }
    var timeframe: Timeframe { get }
    var pricePrecision: ChartPricePrecision { get }
    var theme: DesignTheme { get }
    var isDark: Bool { get }
    var resetTrigger: Int { get }
    var onCrosshairChange: (ChartCrosshairReadout?) -> Void { get }
}

/// Persisted overlay layer visibility toggles for full-screen native charts.
public struct ChartOverlayLayerSet: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let tradeLevels = ChartOverlayLayerSet(rawValue: 1 << 0)
    public static let zones = ChartOverlayLayerSet(rawValue: 1 << 1)
    public static let traps = ChartOverlayLayerSet(rawValue: 1 << 2)
    public static let walls = ChartOverlayLayerSet(rawValue: 1 << 3)
    public static let movingAverages = ChartOverlayLayerSet(rawValue: 1 << 4)
    public static let riskRewardZones = ChartOverlayLayerSet(rawValue: 1 << 5)
    public static let killzoneBands = ChartOverlayLayerSet(rawValue: 1 << 6)

    public static let defaultVisible: ChartOverlayLayerSet = [
        .tradeLevels,
        .zones,
        .traps,
        .walls,
        .movingAverages,
        .riskRewardZones
    ]
    public static let all: ChartOverlayLayerSet = [
        .tradeLevels,
        .zones,
        .traps,
        .walls,
        .movingAverages,
        .riskRewardZones,
        .killzoneBands
    ]
    public static let appStorageKey = "com.bilal.confluence.chartOverlayLayers"
}

/// One-shot viewport jump command centering the native canvas on a target candle timestamp
/// and optional focused price range (used by Replay Jump pills and Return-to-Setup bookmark).
public struct ChartViewportJumpRequest: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let targetEpochSeconds: TimeInterval
    public let focusPriceRange: ClosedRange<Double>?

    public init(
        id: UUID = UUID(),
        targetEpochSeconds: TimeInterval,
        focusPriceRange: ClosedRange<Double>? = nil
    ) {
        self.id = id
        self.targetEpochSeconds = targetEpochSeconds
        self.focusPriceRange = focusPriceRange
    }
}

/// Single anchor vertex for the interactive 2-point native chart ruler.
public struct ChartRulerPoint: Sendable, Equatable {
    public let barIndex: Int
    public let epochSeconds: TimeInterval
    public let price: Double

    public init(barIndex: Int, epochSeconds: TimeInterval, price: Double) {
        self.barIndex = barIndex
        self.epochSeconds = epochSeconds
        self.price = price
    }
}

/// Deterministic distance, percentage, bar-count, and R-multiple readout between two chart ruler anchors.
public struct ChartRulerMeasurement: Sendable, Equatable {
    public let start: ChartRulerPoint
    public let end: ChartRulerPoint

    public init(start: ChartRulerPoint, end: ChartRulerPoint) {
        self.start = start
        self.end = end
    }

    public var priceDelta: Double {
        end.price - start.price
    }

    public var percentDelta: Double {
        guard start.price.isFinite, start.price > 0, end.price.isFinite else { return 0.0 }
        let pct = ((end.price - start.price) / start.price) * 100.0
        return pct.isFinite ? pct : 0.0
    }

    public var barCount: Int {
        abs(end.barIndex - start.barIndex)
    }

    public var durationSeconds: TimeInterval {
        let delta = abs(end.epochSeconds - start.epochSeconds)
        return delta.isFinite ? delta : 0.0
    }

    /// Signed R-multiple relative to the active setup's stop distance (`|entry - stopLoss|`).
    /// Positive when price delta moves favorably with `direction` (or upward when `direction` is `nil`/`.long`).
    public func rMultiple(
        entryPrice: Double?,
        stopLoss: Double?,
        direction: TradeDirection? = nil
    ) -> Double? {
        guard let entry = entryPrice,
              let sl = stopLoss,
              entry.isFinite,
              sl.isFinite,
              priceDelta.isFinite
        else { return nil }
        let risk = abs(entry - sl)
        let minRisk = max(abs(entry) * 1e-12, Double.leastNormalMagnitude)
        guard risk.isFinite, risk > minRisk else { return nil }
        let sign = (direction == .short) ? -1.0 : 1.0
        let r = (priceDelta * sign) / risk
        return r.isFinite ? r : nil
    }
}

