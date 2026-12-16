import Foundation

// MARK: - Horizontal Viewport (Continuous Coordinates, Right Breathing Room & Anchored Pinch)

/// Pure deterministic horizontal viewport for the native Levels candlestick chart.
/// Bar `i` occupies logical horizontal interval `[Double(i), Double(i) + 1.0]` with center at `Double(i) + 0.5`.
public struct NativeChartHorizontalViewport: Codable, Sendable, Equatable, Hashable {
    public static let minVisibleBars: Double = 12.0
    public static let maxVisibleBars: Double = 220.0
    /// Default viewport shows ~42 real candles + ~4 bars of right breathing room (total ~46 logical bars).
    public static let defaultVisibleCandles: Double = 42.0
    public static let defaultRightPaddingFraction: Double = 0.095

    public private(set) var visibleBars: Double
    public private(set) var rightEdgeIndex: Double
    public private(set) var isAnchoredAtLatest: Bool

    public init(
        visibleBars: Double = 46.0,
        rightEdgeIndex: Double = 46.0,
        isAnchoredAtLatest: Bool = true
    ) {
        let clampedVis = Self.clampVisibleBars(visibleBars)
        self.visibleBars = clampedVis
        self.rightEdgeIndex = rightEdgeIndex.isFinite ? rightEdgeIndex : clampedVis
        self.isAnchoredAtLatest = isAnchoredAtLatest
    }

    enum CodingKeys: String, CodingKey {
        case visibleBars, rightEdgeIndex, isAnchoredAtLatest
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawVis = (try? c.decode(Double.self, forKey: .visibleBars)) ?? (Self.defaultVisibleCandles + 4.0)
        let rawRight = (try? c.decode(Double.self, forKey: .rightEdgeIndex)) ?? rawVis
        let rawAnchored = (try? c.decode(Bool.self, forKey: .isAnchoredAtLatest)) ?? true
        self.init(visibleBars: rawVis, rightEdgeIndex: rawRight, isAnchoredAtLatest: rawAnchored)
    }

    public var leftEdgeIndex: Double {
        rightEdgeIndex - visibleBars
    }

    public static func clampVisibleBars(_ value: Double) -> Double {
        guard value.isFinite else { return defaultVisibleCandles + 4.0 }
        return min(maxVisibleBars, max(minVisibleBars, value))
    }

    /// Dynamic right-side breathing room (~4 bars at default zoom, scales gently with zoom).
    public static func rightPaddingBars(forVisibleBars visible: Double) -> Double {
        let safeVis = clampVisibleBars(visible)
        return min(6.0, max(2.0, safeVis * defaultRightPaddingFraction))
    }

    /// Right-edge logical coordinate when anchored on the latest bar with breathing room.
    public static func latestRightEdge(totalBars: Int, visibleBars: Double) -> Double {
        let pad = rightPaddingBars(forVisibleBars: visibleBars)
        return Double(max(totalBars, 1)) + pad
    }

    public static func minRightEdge(totalBars: Int, visibleBars: Double) -> Double {
        let safeVis = clampVisibleBars(visibleBars)
        let latest = latestRightEdge(totalBars: totalBars, visibleBars: safeVis)
        guard totalBars > 0 else { return latest }
        return min(latest, safeVis)
    }

    /// Creates the default opening viewport focused on the latest ~42 candles with right breathing room.
    public static func initial(totalBars: Int) -> NativeChartHorizontalViewport {
        guard totalBars > 0 else {
            return NativeChartHorizontalViewport(
                visibleBars: defaultVisibleCandles + 4.0,
                rightEdgeIndex: defaultVisibleCandles + 4.0,
                isAnchoredAtLatest: true
            )
        }
        let targetCandles = min(defaultVisibleCandles, max(minVisibleBars - 2.0, Double(totalBars)))
        let pad = rightPaddingBars(forVisibleBars: targetCandles + 4.0)
        let vis = clampVisibleBars(targetCandles + pad)
        let right = Double(totalBars) + rightPaddingBars(forVisibleBars: vis)
        return NativeChartHorizontalViewport(
            visibleBars: vis,
            rightEdgeIndex: right,
            isAnchoredAtLatest: true
        )
    }

    /// Returns the half-open slice of candle indices intersecting the visible viewport.
    public func visibleBarRange(totalBars: Int) -> Range<Int> {
        guard totalBars > 0 else { return 0..<0 }
        let start = max(0, Int(floor(leftEdgeIndex)))
        let end = min(totalBars, Int(ceil(rightEdgeIndex)))
        if start < end {
            return start..<end
        }
        let clampedStart = max(0, min(totalBars - 1, start))
        return clampedStart..<min(totalBars, clampedStart + 1)
    }

    /// Maps a logical bar coordinate (e.g. `Double(idx) + 0.5` for bar center) to X pixels.
    public func xPosition(forLogicalIndex logicalIndex: Double, plotWidth: Double) -> Double {
        guard plotWidth.isFinite, plotWidth > 0 else { return 0 }
        return ((logicalIndex - leftEdgeIndex) / max(visibleBars, 1.0)) * plotWidth
    }

    /// Maps an X pixel position to the nearest bar index in `0..<totalBars`.
    public func barIndex(atX x: Double, plotWidth: Double, totalBars: Int) -> Int? {
        guard totalBars > 0, plotWidth.isFinite, plotWidth > 0, x.isFinite else { return nil }
        let logical = leftEdgeIndex + (x / plotWidth) * visibleBars
        let idx = Int(floor(logical))
        return max(0, min(totalBars - 1, idx))
    }

    /// Pans horizontally by `deltaPixels` (positive = dragging right = moving toward older bars).
    public func panned(
        byHorizontalPixels deltaPixels: Double,
        plotWidth: Double,
        totalBars: Int
    ) -> NativeChartHorizontalViewport {
        guard deltaPixels.isFinite, plotWidth.isFinite, plotWidth > 0 else { return self }
        let deltaBars = (deltaPixels / plotWidth) * visibleBars
        return panned(byBars: deltaBars, totalBars: totalBars)
    }

    /// Pans horizontally by `deltaBars` (positive = moving toward older bars on the left).
    /// Snaps to `maxRight` ONLY when panning toward the right edge (`deltaBars <= 0`) or already flush,
    /// NEVER when panning left (`deltaBars > 0`), eliminating 120Hz left-inertia deadlock.
    public func panned(byBars deltaBars: Double, totalBars: Int) -> NativeChartHorizontalViewport {
        guard deltaBars.isFinite else { return self }
        let maxRight = Self.latestRightEdge(totalBars: totalBars, visibleBars: visibleBars)
        let minRight = Self.minRightEdge(totalBars: totalBars, visibleBars: visibleBars)
        let clamped = min(maxRight, max(minRight, rightEdgeIndex - deltaBars))
        let anchored = (deltaBars <= 0 && (maxRight - clamped) <= 0.35) || (maxRight - clamped) <= 1e-6
        return NativeChartHorizontalViewport(
            visibleBars: visibleBars,
            rightEdgeIndex: anchored ? maxRight : clamped,
            isAnchoredAtLatest: anchored
        )
    }

    /// Zooms horizontally around `anchorFraction` (`0.0 = left edge`, `1.0 = right edge`),
    /// or stays locked to the right edge with breathing room when `isAnchoredAtLatest == true`.
    public func pinched(
        scale: Double,
        anchorFraction: Double,
        totalBars: Int
    ) -> NativeChartHorizontalViewport {
        guard scale.isFinite, scale > 0.01 else { return self }
        let newVisible = Self.clampVisibleBars(visibleBars / scale)
        let maxRight = Self.latestRightEdge(totalBars: totalBars, visibleBars: newVisible)
        let minRight = Self.minRightEdge(totalBars: totalBars, visibleBars: newVisible)

        if isAnchoredAtLatest {
            return NativeChartHorizontalViewport(
                visibleBars: newVisible,
                rightEdgeIndex: maxRight,
                isAnchoredAtLatest: true
            )
        }

        let clampedAnchor = min(1.0, max(0.0, anchorFraction.isFinite ? anchorFraction : 0.5))
        let anchorBar = leftEdgeIndex + clampedAnchor * visibleBars
        let proposedRight = anchorBar + (1.0 - clampedAnchor) * newVisible
        let clampedRight = min(maxRight, max(minRight, proposedRight))
        let anchored = (maxRight - clampedRight) <= 0.35
        return NativeChartHorizontalViewport(
            visibleBars: newVisible,
            rightEdgeIndex: anchored ? maxRight : clampedRight,
            isAnchoredAtLatest: anchored
        )
    }

    /// Keeps right-edge lock when live ticks add a forming bar or roll over a candle,
    /// without disturbing historical scroll position when panned left.
    public func synced(forTotalBars newTotalBars: Int) -> NativeChartHorizontalViewport {
        guard newTotalBars > 0 else { return self }
        let maxRight = Self.latestRightEdge(totalBars: newTotalBars, visibleBars: visibleBars)
        if isAnchoredAtLatest {
            return NativeChartHorizontalViewport(
                visibleBars: visibleBars,
                rightEdgeIndex: maxRight,
                isAnchoredAtLatest: true
            )
        }
        let minRight = Self.minRightEdge(totalBars: newTotalBars, visibleBars: visibleBars)
        let clamped = min(maxRight, max(minRight, rightEdgeIndex))
        let anchored = (maxRight - clamped) <= 0.35
        return NativeChartHorizontalViewport(
            visibleBars: visibleBars,
            rightEdgeIndex: anchored ? maxRight : clamped,
            isAnchoredAtLatest: anchored
        )
    }

    /// Preserves the exact visible candles on screen when `prependedCount` older bars are prepended to history.
    public func shifted(byPrependedBars prependedCount: Int, newTotalBars: Int) -> NativeChartHorizontalViewport {
        guard prependedCount > 0, newTotalBars > 0 else { return synced(forTotalBars: newTotalBars) }
        let maxRight = Self.latestRightEdge(totalBars: newTotalBars, visibleBars: visibleBars)
        if isAnchoredAtLatest {
            return NativeChartHorizontalViewport(
                visibleBars: visibleBars,
                rightEdgeIndex: maxRight,
                isAnchoredAtLatest: true
            )
        }
        let minRight = Self.minRightEdge(totalBars: newTotalBars, visibleBars: visibleBars)
        let shiftedRight = min(maxRight, max(minRight, rightEdgeIndex + Double(prependedCount)))
        let anchored = (maxRight - shiftedRight) <= 1e-6
        return NativeChartHorizontalViewport(
            visibleBars: visibleBars,
            rightEdgeIndex: anchored ? maxRight : shiftedRight,
            isAnchoredAtLatest: anchored
        )
    }

    /// Adjusts horizontal framing so `indices` (e.g., strategy formation candles) are comfortably visible.
    /// Keeps the latest bars visible whenever the formation sits within recent history.
    public func framing(indices: [Int], totalBars: Int) -> NativeChartHorizontalViewport {
        guard totalBars > 0 else { return self }
        let valid = indices.filter { $0 >= 0 && $0 < totalBars }
        guard let minIdx = valid.min(), let maxIdx = valid.max() else { return self }

        // Already comfortably visible inside current viewport
        if Double(minIdx) >= leftEdgeIndex + 1.5 && Double(maxIdx) + 1.0 <= rightEdgeIndex - 1.5 {
            return self
        }

        // If formation is close enough to latest bars, show both formation and latest bars cleanly
        let distanceFromLatest = totalBars - minIdx
        if distanceFromLatest <= 95 {
            let neededCandles = Double(distanceFromLatest) + 5.0
            let pad = Self.rightPaddingBars(forVisibleBars: max(visibleBars, neededCandles + 4.0))
            let newVis = Self.clampVisibleBars(max(visibleBars, neededCandles + pad))
            let right = Self.latestRightEdge(totalBars: totalBars, visibleBars: newVis)
            return NativeChartHorizontalViewport(
                visibleBars: newVis,
                rightEdgeIndex: right,
                isAnchoredAtLatest: true
            )
        }

        // Otherwise pan smoothly to frame the full historical formation (up to maxVisibleBars without clipping wide formations)
        let span = Double(maxIdx - minIdx + 1)
        let newVis = Self.clampVisibleBars(max(visibleBars, span + 14.0))
        let maxRight = Self.latestRightEdge(totalBars: totalBars, visibleBars: newVis)
        let minRight = Self.minRightEdge(totalBars: totalBars, visibleBars: newVis)
        let trailingMargin = max(6.0, (newVis - span) * 0.45)
        let proposedRight = Double(maxIdx + 1) + trailingMargin
        let clampedRight = min(maxRight, max(minRight, proposedRight))
        let anchored = (maxRight - clampedRight) <= 0.35
        return NativeChartHorizontalViewport(
            visibleBars: newVis,
            rightEdgeIndex: anchored ? maxRight : clampedRight,
            isAnchoredAtLatest: anchored
        )
    }
}

// MARK: - Vertical Auto-Fit, 2D Pan, Axis Stretch & Anti-Squash Strategy Edge Notice

public enum OffScreenEdgeDirection: String, Codable, Sendable, Equatable, Hashable {
    case above
    case below
}

public struct OffScreenStrategyEdgeNotice: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(strategyID)-\(direction.rawValue)" }
    public let strategyID: String
    public let label: String
    public let direction: OffScreenEdgeDirection
    public let targetPrice: Double
    public let zoneTop: Double?
    public let zoneBottom: Double?

    public init(
        strategyID: String,
        label: String,
        direction: OffScreenEdgeDirection,
        targetPrice: Double,
        zoneTop: Double? = nil,
        zoneBottom: Double? = nil
    ) {
        self.strategyID = strategyID
        self.label = label
        self.direction = direction
        self.targetPrice = targetPrice
        self.zoneTop = zoneTop
        self.zoneBottom = zoneBottom
    }
}

public struct StrategyFocusPriceRange: Sendable, Equatable {
    public let strategyID: String
    public let label: String
    public let low: Double
    public let high: Double

    public init(strategyID: String, label: String, low: Double, high: Double) {
        self.strategyID = strategyID
        self.label = label
        self.low = min(low, high)
        self.high = max(low, high)
    }

    public var midpoint: Double { low * 0.5 + high * 0.5 }
}

public struct NativeChartVerticalBoundsResult: Sendable, Equatable {
    public let lowBound: Double
    public let highBound: Double
    public let offScreenStrategyNotice: OffScreenStrategyEdgeNotice?

    public var span: Double { max(highBound - lowBound, 1e-12) }

    public init(
        lowBound: Double,
        highBound: Double,
        offScreenStrategyNotice: OffScreenStrategyEdgeNotice? = nil
    ) {
        self.lowBound = lowBound
        self.highBound = highBound
        self.offScreenStrategyNotice = offScreenStrategyNotice
    }
}

public enum NativeChartVerticalBounds {
    public static let defaultPaddingFraction: Double = 0.11
    public static let defaultMaxStrategyExpansion: Double = 1.65

    /// Computes Auto-Fit Y-axis bounds.
    /// - When `includeSetupLevels` is true (viewing latest bars / signal area), Entry, SL, T1, and T2
    ///   are always included cleanly inside the screen so they are never cut off.
    /// - When a focused strategy zone sits too far vertically (would stretch total span by `> 1.65x`),
    ///   candles are NOT squashed flat; instead `offScreenStrategyNotice` is emitted so the UI can show
    ///   a compact top/bottom edge pill to slide to it.
    public static func computeAutoFit(
        visibleCandles: [Candle],
        includeSetupLevels: Bool,
        overlayModel: ChartSignalOverlayModel,
        focusedStrategyRange: StrategyFocusPriceRange? = nil,
        maxStrategyExpansion: Double = defaultMaxStrategyExpansion,
        paddingFraction: Double = defaultPaddingFraction
    ) -> NativeChartVerticalBoundsResult {
        var minY = Double.infinity
        var maxY = -Double.infinity
        var refClose: Double? = nil

        for bar in visibleCandles {
            if bar.low.isFinite && bar.low > 0 && bar.low < minY { minY = bar.low }
            if bar.high.isFinite && bar.high > 0 && bar.high > maxY { maxY = bar.high }
            if bar.close.isFinite && bar.close > 0 { refClose = bar.close }
        }

        if !minY.isFinite || !maxY.isFinite || minY > maxY {
            let candidateFallback: Double? = overlayModel.entryPrice
                ?? overlayModel.livePrice
                ?? overlayModel.entryLow
                ?? overlayModel.entryHigh
                ?? (includeSetupLevels ? (overlayModel.stopLoss ?? overlayModel.takeProfit1) : nil)
            let fallback: Double
            if let candidate = candidateFallback, candidate.isFinite, candidate > 0 {
                fallback = candidate
            } else {
                fallback = 1.0
            }
            minY = fallback * 0.99
            let hiFallback = fallback * 1.01
            maxY = hiFallback.isFinite ? hiFallback : fallback
            refClose = fallback
        }

        if includeSetupLevels {
            let coreLevels: [Double?] = [
                overlayModel.entryLow,
                overlayModel.entryHigh,
                overlayModel.entryPrice,
                overlayModel.stopLoss,
                overlayModel.takeProfit1,
                overlayModel.isTP2Enabled ? overlayModel.takeProfit2 : nil
            ]
            for level in coreLevels {
                if let p = level, p.isFinite, p > 0 {
                    minY = min(minY, p)
                    maxY = max(maxY, p)
                }
            }
            if let live = overlayModel.livePrice, live.isFinite, live > 0, let rc = refClose, rc > 0 {
                let dev = abs(live - rc) / rc
                if dev <= 0.35 {
                    minY = min(minY, live)
                    maxY = max(maxY, live)
                }
            }
        }

        let mid = minY * 0.5 + maxY * 0.5
        let baseSpan = max(maxY - minY, max(abs(mid) * 0.001, 1e-9))

        var edgeNotice: OffScreenStrategyEdgeNotice? = nil
        if let focus = focusedStrategyRange,
           focus.low.isFinite, focus.high.isFinite, focus.low > 0, focus.high > 0, focus.low <= focus.high {
            let expandedMin = min(minY, focus.low)
            let expandedMax = max(maxY, focus.high)
            let expandedSpan = expandedMax - expandedMin
            let limitMultiple = max(1.15, maxStrategyExpansion)

            if expandedSpan <= baseSpan * limitMultiple {
                minY = expandedMin
                maxY = expandedMax
            } else {
                // Keep candles readable and emit an edge pill toward the distant zone
                let focusMid = focus.midpoint
                let dir: OffScreenEdgeDirection = focusMid >= mid ? .above : .below
                edgeNotice = OffScreenStrategyEdgeNotice(
                    strategyID: focus.strategyID,
                    label: focus.label,
                    direction: dir,
                    targetPrice: focusMid,
                    zoneTop: focus.high,
                    zoneBottom: focus.low
                )
            }
        }

        let finalMid = minY * 0.5 + maxY * 0.5
        let finalSpan = max(maxY - minY, max(abs(finalMid) * 0.001, 1e-9))
        let safePad = min(0.30, max(0.03, paddingFraction))
        let rawPad = finalSpan * safePad
        let pad = rawPad.isFinite ? rawPad : 0.0
        let relativeFloor = max(Double.leastNormalMagnitude, minY * 0.005)
        let rawLow = minY - pad
        var lowBound = (rawLow.isFinite && rawLow > relativeFloor) ? rawLow : relativeFloor
        let rawHigh = maxY + pad
        var highBound = rawHigh.isFinite ? rawHigh : maxY
        if !lowBound.isFinite || lowBound <= 0 {
            lowBound = 0.99
        }
        if !highBound.isFinite || highBound <= lowBound {
            let bumped = lowBound.nextUp
            if bumped.isFinite && bumped > lowBound {
                highBound = bumped
            } else {
                lowBound = max(Double.leastNormalMagnitude, lowBound * 0.99)
                highBound = maxY.isFinite && maxY > lowBound ? maxY : 1.01
            }
        }

        return NativeChartVerticalBoundsResult(
            lowBound: lowBound,
            highBound: highBound,
            offScreenStrategyNotice: edgeNotice
        )
    }

    /// Evaluates whether a focused strategy zone lies outside manual Y bounds so an edge pill can still appear.
    public static func evaluateManualEdgeNotice(
        lowBound: Double,
        highBound: Double,
        focusedStrategyRange: StrategyFocusPriceRange?
    ) -> OffScreenStrategyEdgeNotice? {
        guard let focus = focusedStrategyRange,
              focus.low.isFinite, focus.high.isFinite, focus.low > 0, focus.high > 0,
              lowBound.isFinite, highBound.isFinite, highBound > lowBound else {
            return nil
        }
        if focus.low > highBound {
            return OffScreenStrategyEdgeNotice(
                strategyID: focus.strategyID,
                label: focus.label,
                direction: .above,
                targetPrice: focus.midpoint,
                zoneTop: focus.high,
                zoneBottom: focus.low
            )
        }
        if focus.high < lowBound {
            return OffScreenStrategyEdgeNotice(
                strategyID: focus.strategyID,
                label: focus.label,
                direction: .below,
                targetPrice: focus.midpoint,
                zoneTop: focus.high,
                zoneBottom: focus.low
            )
        }
        return nil
    }

    /// Pans vertical bounds 1:1 with finger drag (`deltaPixels > 0` drags down -> candles move down -> bounds shift up).
    public static func pannedVertically(
        startLow: Double,
        startHigh: Double,
        deltaPixels: Double,
        plotHeight: Double
    ) -> (low: Double, high: Double) {
        guard startLow.isFinite, startHigh.isFinite, startHigh > startLow,
              deltaPixels.isFinite, plotHeight.isFinite, plotHeight > 1 else {
            return (startLow, startHigh)
        }
        let span = startHigh - startLow
        // Screen Y grows downward while price grows upward: dragging down (+deltaPixels) shifts visible window UP (+deltaPrice) so candles move down with your finger.
        let deltaPrice = (deltaPixels / plotHeight) * span
        var newLow = startLow + deltaPrice
        var newHigh = startHigh + deltaPrice
        let minAllowedLow = max(Double.leastNormalMagnitude, span * 0.001)
        if newLow < minAllowedLow {
            let shift = minAllowedLow - newLow
            newLow += shift
            newHigh += shift
        }
        return (newLow, newHigh)
    }

    /// Scales vertical bounds around the midpoint when dragging the right price axis (`deltaPixels > 0` drags down -> compresses candles / expands price span).
    public static func scaledVertically(
        startLow: Double,
        startHigh: Double,
        deltaPixels: Double,
        referenceSpan: Double
    ) -> (low: Double, high: Double) {
        guard startLow.isFinite, startHigh.isFinite, startHigh > startLow,
              deltaPixels.isFinite, referenceSpan.isFinite, referenceSpan > 0 else {
            return (startLow, startHigh)
        }
        let startSpan = startHigh - startLow
        let mid = (startLow + startHigh) * 0.5
        let factor = exp(deltaPixels / 160.0)
        let minSpan = max(referenceSpan * 0.15, Double.leastNormalMagnitude)
        let maxSpan = max(referenceSpan * 8.0, minSpan * 2.0)
        let nextSpan = min(maxSpan, max(minSpan, startSpan * factor))
        let half = nextSpan * 0.5
        let floorLow = max(Double.leastNormalMagnitude, mid * 0.001)
        let newLow = max(floorLow, mid - half)
        let newHigh = max(newLow + minSpan * 0.1, mid + half)
        return (newLow, newHigh)
    }

    /// Smoothly slides manual Y bounds to center `targetPrice` without squashing the current vertical span.
    public static func centered(
        on targetPrice: Double,
        preservingSpan currentSpan: Double
    ) -> (low: Double, high: Double) {
        guard targetPrice.isFinite, targetPrice > 0, currentSpan.isFinite, currentSpan > 0 else {
            return (0, 1)
        }
        let half = currentSpan * 0.5
        let floorLow = max(Double.leastNormalMagnitude, targetPrice * 0.001)
        let low = max(floorLow, targetPrice - half)
        let high = max(low + currentSpan, targetPrice + half)
        return (low, high)
    }
}

// MARK: - Collision-Free Right-Axis Pill Layout (Weighted PAVA)

public struct RightAxisPillInput: Sendable, Equatable {
    public let id: String
    public let targetY: Double
    public let priority: Int

    public init(id: String, targetY: Double, priority: Int) {
        self.id = id
        self.targetY = targetY
        self.priority = priority
    }
}

public struct RightAxisPillPlacement: Sendable, Equatable {
    public let id: String
    public let targetY: Double
    public let resolvedY: Double
    public let needsLeaderTick: Bool

    public init(id: String, targetY: Double, resolvedY: Double, needsLeaderTick: Bool) {
        self.id = id
        self.targetY = targetY
        self.resolvedY = resolvedY
        self.needsLeaderTick = needsLeaderTick
    }
}

public enum RightAxisPillLayout {
    public static let defaultPillHeight: Double = 15.0
    public static let defaultMinGap: Double = 2.0

    /// Deterministic priority-weighted 1D non-overlapping placement for right-axis price pills.
    /// Higher-priority pills (Entry > SL > T1 > T2 > LIVE > Strategy > TRAP > BID/ASK) stay anchored
    /// closest to their true price lines while lower-priority pills yield cleanly with zero overlap.
    public static func resolve(
        items: [RightAxisPillInput],
        plotHeight: Double,
        pillHeight: Double = defaultPillHeight,
        minGap: Double = defaultMinGap
    ) -> [RightAxisPillPlacement] {
        guard pillHeight.isFinite, pillHeight > 0,
              minGap.isFinite, minGap >= 0,
              plotHeight.isFinite, plotHeight > pillHeight + 4.0 else { return [] }
        let finiteItems = items.filter { $0.targetY.isFinite }
        guard !finiteItems.isEmpty else { return [] }
        let step = max(1.0, pillHeight + minGap)
        let minY = pillHeight * 0.5 + 2.0
        let maxY = plotHeight - pillHeight * 0.5 - 2.0
        let usable = max(0.0, maxY - minY)
        let maxFitCount = max(1, Int(floor(usable / step)) + 1)

        // If viewport is unusually tiny, keep highest-priority pills so core trade levels never collide.
        let keptItems: [RightAxisPillInput]
        if finiteItems.count > maxFitCount {
            let topByPriority = finiteItems.sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.id < rhs.id
            }
            keptItems = Array(topByPriority.prefix(maxFitCount))
        } else {
            keptItems = finiteItems
        }

        // Order top-to-bottom by clamped target Y
        let ordered = keptItems.sorted { lhs, rhs in
            let ly = min(maxY, max(minY, lhs.targetY))
            let ry = min(maxY, max(minY, rhs.targetY))
            if abs(ly - ry) > 1e-6 { return ly < ry }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.id < rhs.id
        }

        struct Block {
            var start: Int
            var end: Int
            var weightedSum: Double
            var totalWeight: Double
            var mean: Double { weightedSum / max(totalWeight, 1e-9) }
        }

        var blocks: [Block] = []
        blocks.reserveCapacity(ordered.count)

        for (i, item) in ordered.enumerated() {
            let clamped = min(maxY, max(minY, item.targetY))
            let shifted = clamped - Double(i) * step
            let p = Double(max(1, item.priority))
            let w = p * p
            var current = Block(start: i, end: i, weightedSum: shifted * w, totalWeight: w)
            while let last = blocks.last, last.mean > current.mean {
                blocks.removeLast()
                current = Block(
                    start: last.start,
                    end: current.end,
                    weightedSum: last.weightedSum + current.weightedSum,
                    totalWeight: last.totalWeight + current.totalWeight
                )
            }
            blocks.append(current)
        }

        var resolved = [Double](repeating: minY, count: ordered.count)
        for block in blocks {
            let mean = block.mean
            for idx in block.start...block.end {
                resolved[idx] = mean + Double(idx) * step
            }
        }

        // Enforce strict [minY, maxY] bounds while preserving >= step separation
        resolved[0] = max(minY, resolved[0])
        if resolved.count > 1 {
            for i in 1..<resolved.count {
                resolved[i] = max(resolved[i], resolved[i - 1] + step)
            }
            let lastIdx = resolved.count - 1
            resolved[lastIdx] = min(maxY, resolved[lastIdx])
            for i in stride(from: lastIdx - 1, through: 0, by: -1) {
                resolved[i] = min(resolved[i], resolved[i + 1] - step)
            }
        } else {
            resolved[0] = min(maxY, max(minY, resolved[0]))
        }

        return ordered.enumerated().map { idx, item in
            let finalY = resolved[idx]
            return RightAxisPillPlacement(
                id: item.id,
                targetY: item.targetY,
                resolvedY: finalY,
                needsLeaderTick: abs(finalY - item.targetY) > 2.0
            )
        }
    }

    /// True if a background price grid label at `gridY` would visually collide with any placed pill.
    public static func collidesWithAnyPill(
        gridY: Double,
        placements: [RightAxisPillPlacement],
        pillHeight: Double = defaultPillHeight,
        clearance: Double = 3.0
    ) -> Bool {
        let minDistance = pillHeight * 0.5 + 6.0 + clearance
        return placements.contains { abs($0.resolvedY - gridY) < minDistance }
    }
}

// MARK: - Collision-Free X-Axis Date/Time Tick Layout

public struct XAxisTickPlacement: Sendable, Equatable {
    public let barIndex: Int
    public let x: Double

    public init(barIndex: Int, x: Double) {
        self.barIndex = barIndex
        self.x = x
    }
}

public enum XAxisTickLayout {
    /// Picks cleanly spaced bar indices for the bottom date/time axis with strict zero-collision guarantee.
    public static func resolve(
        viewport: NativeChartHorizontalViewport,
        totalBars: Int,
        plotWidth: Double,
        estimatedLabelWidth: Double,
        minGap: Double = 10.0
    ) -> [XAxisTickPlacement] {
        guard totalBars > 0, plotWidth.isFinite, plotWidth > 40.0 else { return [] }
        let safeLabelW = max(24.0, estimatedLabelWidth)
        let halfW = safeLabelW * 0.5
        let minCenterX = halfW + 4.0
        let maxCenterX = plotWidth - halfW - 4.0
        guard maxCenterX >= minCenterX else { return [] }

        let visibleRange = viewport.visibleBarRange(totalBars: totalBars)
        guard !visibleRange.isEmpty else { return [] }

        let stepX = plotWidth / max(viewport.visibleBars, 1.0)
        let requiredPixelStep = safeLabelW + max(4.0, minGap)
        let rawBarStep = max(1, Int(ceil(requiredPixelStep / max(stepX, 0.1))))

        // Snap stride to clean visual multiples (1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 25, 30, 40, 50)
        let niceSteps = [1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 25, 30, 40, 50, 60, 80, 100]
        let barStep = niceSteps.first(where: { $0 >= rawBarStep }) ?? rawBarStep

        let firstAligned = ((visibleRange.lowerBound + barStep - 1) / barStep) * barStep
        var placements: [XAxisTickPlacement] = []
        var lastPlacedX = -Double.infinity

        var idx = firstAligned
        while idx < visibleRange.upperBound {
            let cx = viewport.xPosition(forLogicalIndex: Double(idx) + 0.5, plotWidth: plotWidth)
            if cx.isFinite && cx >= minCenterX && cx <= maxCenterX && (cx - lastPlacedX) >= requiredPixelStep {
                placements.append(XAxisTickPlacement(barIndex: idx, x: cx))
                lastPlacedX = cx
            }
            idx += barStep
        }

        // Fallback if stride skipped every bar in a narrow viewport:
        // prefer a visible bar whose true center lies within [minCenterX, maxCenterX] before clamping.
        if placements.isEmpty {
            let targetCenterX = plotWidth * 0.5
            let inBoundsCandidate = visibleRange
                .map { ($0, viewport.xPosition(forLogicalIndex: Double($0) + 0.5, plotWidth: plotWidth)) }
                .filter { $0.1.isFinite && $0.1 >= minCenterX && $0.1 <= maxCenterX }
                .min { abs($0.1 - targetCenterX) < abs($1.1 - targetCenterX) }

            if let best = inBoundsCandidate {
                placements.append(XAxisTickPlacement(barIndex: best.0, x: best.1))
            } else {
                let midIdx = (visibleRange.lowerBound + visibleRange.upperBound - 1) / 2
                let cx = viewport.xPosition(forLogicalIndex: Double(midIdx) + 0.5, plotWidth: plotWidth)
                let clampedX = min(maxCenterX, max(minCenterX, cx.isFinite ? cx : targetCenterX))
                placements.append(XAxisTickPlacement(barIndex: midIdx, x: clampedX))
            }
        }

        return placements
    }
}
