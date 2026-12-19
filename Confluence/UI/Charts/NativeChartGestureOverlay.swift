import SwiftUI
import UIKit

/// Native UIKit multi-touch gesture surface for the Levels chart.
/// - Handles smooth 2D plot panning, right-axis vertical stretch/compress, anchored two-finger pinch zoom,
///   long-press crosshair scrubbing, single-tap candle/indicator inspection, and price-axis double-tap Auto-Fit.
/// - Explicitly requires ancestor sheet `UIPanGestureRecognizer`s to fail so dragging down moves candles
///   smoothly instead of triggering or rubber-banding iOS sheet swipe-to-dismiss.
@MainActor
private final class ChartGestureHostView: UIView {
    var lastTwoTouchLocations: (CGPoint, CGPoint)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        captureTwoTouchLocations(from: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        captureTwoTouchLocations(from: event)
    }

    private func captureTwoTouchLocations(from event: UIEvent?) {
        guard let allTouches = event?.allTouches else { return }
        let active = allTouches.filter {
            $0.phase == .began || $0.phase == .moved || $0.phase == .stationary
        }
        guard active.count >= 2 else { return }
        let points = active.prefix(2).map { $0.location(in: self) }
        if points.count == 2 {
            lastTwoTouchLocations = (points[0], points[1])
        }
    }
}

@MainActor
struct NativeChartGestureOverlay: UIViewRepresentable {
    let axisWidth: CGFloat

    let onPlotPanBegan: () -> Void
    let onPlotPanChanged: (CGSize) -> Void
    let onPlotPanEnded: (CGPoint) -> Void

    let onAxisPanBegan: () -> Void
    let onAxisPanChanged: (CGFloat) -> Void
    let onAxisPanEnded: () -> Void

    let onPinchBegan: (CGFloat) -> Void
    let onPinchChanged: (CGFloat, CGFloat) -> Void
    let onPinchEnded: () -> Void

    let onCrosshairBegan: (CGFloat) -> Void
    let onCrosshairChanged: (CGFloat) -> Void
    let onCrosshairEnded: () -> Void

    let onPlotTap: (CGPoint) -> Void
    let onAxisDoubleTap: () -> Void
    let onTwoFingerTap: ((CGPoint, CGPoint) -> Void)?

    init(
        axisWidth: CGFloat,
        onPlotPanBegan: @escaping () -> Void,
        onPlotPanChanged: @escaping (CGSize) -> Void,
        onPlotPanEnded: @escaping (CGPoint) -> Void,
        onAxisPanBegan: @escaping () -> Void,
        onAxisPanChanged: @escaping (CGFloat) -> Void,
        onAxisPanEnded: @escaping () -> Void,
        onPinchBegan: @escaping (CGFloat) -> Void,
        onPinchChanged: @escaping (CGFloat, CGFloat) -> Void,
        onPinchEnded: @escaping () -> Void,
        onCrosshairBegan: @escaping (CGFloat) -> Void,
        onCrosshairChanged: @escaping (CGFloat) -> Void,
        onCrosshairEnded: @escaping () -> Void,
        onPlotTap: @escaping (CGPoint) -> Void,
        onAxisDoubleTap: @escaping () -> Void,
        onTwoFingerTap: ((CGPoint, CGPoint) -> Void)? = nil
    ) {
        self.axisWidth = axisWidth
        self.onPlotPanBegan = onPlotPanBegan
        self.onPlotPanChanged = onPlotPanChanged
        self.onPlotPanEnded = onPlotPanEnded
        self.onAxisPanBegan = onAxisPanBegan
        self.onAxisPanChanged = onAxisPanChanged
        self.onAxisPanEnded = onAxisPanEnded
        self.onPinchBegan = onPinchBegan
        self.onPinchChanged = onPinchChanged
        self.onPinchEnded = onPinchEnded
        self.onCrosshairBegan = onCrosshairBegan
        self.onCrosshairChanged = onCrosshairChanged
        self.onCrosshairEnded = onCrosshairEnded
        self.onPlotTap = onPlotTap
        self.onAxisDoubleTap = onAxisDoubleTap
        self.onTwoFingerTap = onTwoFingerTap
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = ChartGestureHostView(frame: .zero)
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let coord = context.coordinator

        let pan = UIPanGestureRecognizer(target: coord, action: #selector(Coordinator.handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delegate = coord

        let pinch = UIPinchGestureRecognizer(target: coord, action: #selector(Coordinator.handlePinch(_:)))
        pinch.cancelsTouchesInView = false
        pinch.delegate = coord

        let longPress = UILongPressGestureRecognizer(target: coord, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.25
        longPress.allowableMovement = 14
        longPress.cancelsTouchesInView = false
        longPress.delegate = coord

        let singleTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.delegate = coord

        let axisDoubleTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleAxisDoubleTap(_:)))
        axisDoubleTap.numberOfTapsRequired = 2
        axisDoubleTap.cancelsTouchesInView = false
        axisDoubleTap.delegate = coord

        let twoFingerTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.cancelsTouchesInView = false
        twoFingerTap.isEnabled = (onTwoFingerTap != nil)
        twoFingerTap.delegate = coord

        coord.panRecognizer = pan
        coord.pinchRecognizer = pinch
        coord.longPressRecognizer = longPress
        coord.singleTapRecognizer = singleTap
        coord.axisDoubleTapRecognizer = axisDoubleTap
        coord.twoFingerTapRecognizer = twoFingerTap

        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(axisDoubleTap)
        view.addGestureRecognizer(twoFingerTap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.twoFingerTapRecognizer?.isEnabled = (onTwoFingerTap != nil)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private enum PanTarget {
            case none
            case plot
            case axis
        }

        var parent: NativeChartGestureOverlay
        weak var panRecognizer: UIPanGestureRecognizer?
        weak var pinchRecognizer: UIPinchGestureRecognizer?
        weak var longPressRecognizer: UILongPressGestureRecognizer?
        weak var singleTapRecognizer: UITapGestureRecognizer?
        weak var axisDoubleTapRecognizer: UITapGestureRecognizer?
        weak var twoFingerTapRecognizer: UITapGestureRecognizer?

        private var activePanTarget: PanTarget = .none
        private var isPinching: Bool = false
        private var suppressCurrentPanAfterPinch: Bool = false
        private var isCrosshairLongPress: Bool = false

        init(parent: NativeChartGestureOverlay) {
            self.parent = parent
            super.init()
        }

        private func isInAxis(_ location: CGPoint, in view: UIView) -> Bool {
            guard view.bounds.width > 0 else { return false }
            return location.x >= (view.bounds.width - parent.axisWidth)
        }

        // MARK: - UIGestureRecognizerDelegate

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let view = gestureRecognizer.view else { return true }
            if gestureRecognizer === axisDoubleTapRecognizer {
                return isInAxis(gestureRecognizer.location(in: view), in: view)
            }
            if gestureRecognizer === singleTapRecognizer {
                return !isInAxis(gestureRecognizer.location(in: view), in: view)
            }
            if gestureRecognizer === longPressRecognizer {
                return !isInAxis(gestureRecognizer.location(in: view), in: view)
            }
            if gestureRecognizer === twoFingerTapRecognizer {
                guard parent.onTwoFingerTap != nil else { return false }
                if gestureRecognizer.numberOfTouches >= 2 {
                    let p0 = gestureRecognizer.location(ofTouch: 0, in: view)
                    let p1 = gestureRecognizer.location(ofTouch: 1, in: view)
                    return !isInAxis(p0, in: view) && !isInAxis(p1, in: view)
                }
                if let host = view as? ChartGestureHostView, let pair = host.lastTwoTouchLocations {
                    return !isInAxis(pair.0, in: view) && !isInAxis(pair.1, in: view)
                }
                return false
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Allow pinch to engage seamlessly if a second finger lands while a 1-finger pan is active.
            if (gestureRecognizer === panRecognizer && otherGestureRecognizer === pinchRecognizer) ||
               (gestureRecognizer === pinchRecognizer && otherGestureRecognizer === panRecognizer) {
                return true
            }
            return false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Prevent ancestor iOS sheet presentation pan recognizers from hijacking downward chart drags.
            if gestureRecognizer === panRecognizer,
               otherGestureRecognizer is UIPanGestureRecognizer,
               !(otherGestureRecognizer is UIScreenEdgePanGestureRecognizer),
               otherGestureRecognizer.view !== gestureRecognizer.view {
                return true
            }
            return false
        }

        // MARK: - Gesture Handlers

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }

            if isPinching || isCrosshairLongPress {
                if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
                    activePanTarget = .none
                    suppressCurrentPanAfterPinch = false
                }
                return
            }

            switch recognizer.state {
            case .began:
                suppressCurrentPanAfterPinch = false
                let loc = recognizer.location(in: view)
                if isInAxis(loc, in: view) {
                    activePanTarget = .axis
                    parent.onAxisPanBegan()
                } else {
                    activePanTarget = .plot
                    parent.onPlotPanBegan()
                }

            case .changed:
                guard !suppressCurrentPanAfterPinch else { return }
                let translation = recognizer.translation(in: view)
                switch activePanTarget {
                case .plot:
                    parent.onPlotPanChanged(CGSize(width: translation.x, height: translation.y))
                case .axis:
                    parent.onAxisPanChanged(translation.y)
                case .none:
                    break
                }

            case .ended, .cancelled, .failed:
                defer {
                    activePanTarget = .none
                    suppressCurrentPanAfterPinch = false
                }
                guard !suppressCurrentPanAfterPinch else { return }
                let velocity = recognizer.velocity(in: view)
                switch activePanTarget {
                case .plot:
                    parent.onPlotPanEnded(recognizer.state == .ended ? velocity : .zero)
                case .axis:
                    parent.onAxisPanEnded()
                case .none:
                    break
                }

            default:
                break
            }
        }

        private func cancelActivePanIfNeeded() {
            switch activePanTarget {
            case .plot:
                activePanTarget = .none
                parent.onPlotPanEnded(.zero)
            case .axis:
                activePanTarget = .none
                parent.onAxisPanEnded()
            case .none:
                break
            }
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let plotWidth = max(1.0, view.bounds.width - parent.axisWidth)
            let anchorX = min(plotWidth, max(0.0, recognizer.location(in: view).x))

            switch recognizer.state {
            case .began:
                cancelActivePanIfNeeded()
                isPinching = true
                suppressCurrentPanAfterPinch = true
                parent.onPinchBegan(anchorX)

            case .changed:
                let scale = recognizer.scale
                guard scale.isFinite, scale > 0.05 else { return }
                parent.onPinchChanged(scale, anchorX)

            case .ended, .cancelled, .failed:
                isPinching = false
                parent.onPinchEnded()

            default:
                break
            }
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let plotWidth = max(1.0, view.bounds.width - parent.axisWidth)
            let x = min(plotWidth, max(0.0, recognizer.location(in: view).x))

            switch recognizer.state {
            case .began:
                cancelActivePanIfNeeded()
                isCrosshairLongPress = true
                parent.onCrosshairBegan(x)
            case .changed:
                parent.onCrosshairChanged(x)
            case .ended, .cancelled, .failed:
                isCrosshairLongPress = false
                parent.onCrosshairEnded()
            default:
                break
            }
        }

        @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            let loc = recognizer.location(in: view)
            guard !isInAxis(loc, in: view) else { return }
            parent.onPlotTap(loc)
        }

        @objc func handleAxisDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            parent.onAxisDoubleTap()
        }

        @objc func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let view = recognizer.view,
                  let handler = parent.onTwoFingerTap
            else { return }
            let points: (CGPoint, CGPoint)?
            if recognizer.numberOfTouches >= 2 {
                points = (
                    recognizer.location(ofTouch: 0, in: view),
                    recognizer.location(ofTouch: 1, in: view)
                )
            } else if let host = view as? ChartGestureHostView {
                points = host.lastTwoTouchLocations
            } else {
                points = nil
            }
            guard let (p0, p1) = points, !isInAxis(p0, in: view), !isInAxis(p1, in: view) else { return }
            handler(p0, p1)
        }
    }
}

