import Combine
import SceneKit
import SwiftUI
import UIKit
import SignalEngine

// MARK: - Live Computed Market Sentiment Snapshot (Zero Mock Data)

public struct MarketSentimentSnapshot: Equatable, Sendable {
    public let hasData: Bool
    public let dominantPercent: Int
    public let bullishFraction: Double
    public let label: String
    public let direction: TradeDirection
    public let sampleCount: Int

    public static func compute(from signals: [TradeSignal]) -> MarketSentimentSnapshot {
        var bullWeight = 0.0
        var bearWeight = 0.0
        var directionalCount = 0

        for sig in signals where sig.direction == .long || sig.direction == .short {
            let w: Double
            switch sig.category {
            case .strongSignal: w = 1.5
            case .trapAlert: w = 1.0
            case .weakSignal: w = 0.5
            }
            if sig.direction == .long {
                bullWeight += w
            } else {
                bearWeight += w
            }
            directionalCount += 1
        }

        let total = bullWeight + bearWeight
        guard directionalCount > 0, total > 0 else {
            return MarketSentimentSnapshot(
                hasData: false,
                dominantPercent: 0,
                bullishFraction: 0.5,
                label: "Ready",
                direction: .neutral,
                sampleCount: 0
            )
        }

        let bullFrac = min(1.0, max(0.0, bullWeight / total))
        let bullPct = Int((bullFrac * 100.0).rounded())
        let bearPct = 100 - bullPct

        if bullPct >= 53 {
            return MarketSentimentSnapshot(
                hasData: true,
                dominantPercent: bullPct,
                bullishFraction: bullFrac,
                label: "Bullish",
                direction: .long,
                sampleCount: directionalCount
            )
        } else if bearPct >= 53 {
            return MarketSentimentSnapshot(
                hasData: true,
                dominantPercent: bearPct,
                bullishFraction: bullFrac,
                label: "Bearish",
                direction: .short,
                sampleCount: directionalCount
            )
        } else {
            return MarketSentimentSnapshot(
                hasData: true,
                dominantPercent: max(bullPct, bearPct),
                bullishFraction: bullFrac,
                label: "Balanced",
                direction: .neutral,
                sampleCount: directionalCount
            )
        }
    }
}

// MARK: - Real 3D SceneKit Holographic Globe (`SCNView`)

private struct HolographicGlobeSCNView: UIViewRepresentable {
    let isPaused: Bool
    let isLight: Bool
    let sentimentDirection: TradeDirection

    @MainActor
    final class Coordinator {
        var globeNode: SCNNode?
        var atmosphereMaterial: SCNMaterial?
        var lastDirection: TradeDirection = .neutral
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 60
        view.rendersContinuously = false

        let scene = SCNScene()
        scene.background.contents = UIColor.clear

        // Camera
        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 38
        camera.zNear = 0.1
        camera.zFar = 50.0
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0.12, 3.35)
        cameraNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cameraNode)

        // Ambient + warm champagne key light + cool emerald fill light
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = isLight ? 720 : 420
        ambient.light?.color = UIColor(red: 0.90, green: 0.85, blue: 0.72, alpha: 1.0)
        scene.rootNode.addChildNode(ambient)

        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .directional
        keyLight.light?.intensity = 900
        keyLight.light?.color = UIColor(red: 0.96, green: 0.84, blue: 0.56, alpha: 1.0)
        keyLight.position = SCNVector3(2.5, 2.2, 3.0)
        keyLight.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(keyLight)

        let rimLight = SCNNode()
        rimLight.light = SCNLight()
        rimLight.light?.type = .omni
        rimLight.light?.intensity = 650
        rimLight.light?.color = UIColor(red: 0.06, green: 0.90, blue: 0.61, alpha: 1.0)
        rimLight.position = SCNVector3(-2.4, -1.6, 2.0)
        scene.rootNode.addChildNode(rimLight)

        // Main dot-matrix world sphere
        let sphere = SCNSphere(radius: 1.0)
        sphere.segmentCount = 64

        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.roughness.contents = NSNumber(value: 0.55)
        mat.metalness.contents = NSNumber(value: 0.15)
        mat.isDoubleSided = false
        mat.transparencyMode = .aOne

        if let diffuseImg = Self.loadBundledTexture(named: "globe_continents_dots") {
            mat.diffuse.contents = diffuseImg
        } else {
            mat.diffuse.contents = UIColor(red: 0.05, green: 0.08, blue: 0.13, alpha: 0.92)
        }
        if let emissiveImg = Self.loadBundledTexture(named: "globe_emissive_glow") {
            mat.emission.contents = emissiveImg
            mat.emission.intensity = isLight ? 0.85 : 1.45
        } else {
            mat.emission.contents = UIColor(red: 0.90, green: 0.75, blue: 0.41, alpha: 0.45)
        }

        // Custom Fresnel holographic rim shader modifier
        mat.shaderModifiers = [
            .fragment: """
            float3 n = normalize(_surface.normal);
            float3 v = normalize(_surface.view);
            float ndotv = clamp(abs(dot(n, v)), 0.0, 1.0);
            float fresnel = pow(1.0 - ndotv, 2.6);
            float3 goldRim = float3(0.96, 0.84, 0.56);
            float3 emeraldRim = float3(0.06, 0.90, 0.61);
            float mixFactor = clamp(n.y * 0.5 + 0.5, 0.0, 1.0);
            float3 rimColor = mix(emeraldRim, goldRim, mixFactor);
            _output.color.rgb += rimColor * fresnel * 0.85;
            _output.color.a = max(_output.color.a, clamp(fresnel * 0.85 + 0.32, 0.0, 1.0));
            """
        ]
        sphere.materials = [mat]

        let globeNode = SCNNode(geometry: sphere)
        globeNode.eulerAngles = SCNVector3(0.18, -0.45, 0.08)
        let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2.0, z: 0, duration: 28.0))
        globeNode.runAction(spin, forKey: "axialSpin")
        scene.rootNode.addChildNode(globeNode)
        context.coordinator.globeNode = globeNode

        // Subtle tilted luminous orbital rings around the sphere
        let outerRing = SCNTorus(ringRadius: 1.15, pipeRadius: 0.007)
        outerRing.ringSegmentCount = 72
        let outerMat = SCNMaterial()
        outerMat.lightingModel = .constant
        outerMat.diffuse.contents = UIColor(red: 0.96, green: 0.84, blue: 0.56, alpha: isLight ? 0.38 : 0.62)
        outerRing.materials = [outerMat]
        let outerRingNode = SCNNode(geometry: outerRing)
        outerRingNode.eulerAngles = SCNVector3(Float.pi * 0.42, 0.0, 0.24)
        let ringSpin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: 0, z: CGFloat.pi * 2.0, duration: 42.0))
        outerRingNode.runAction(ringSpin, forKey: "ringSpin")
        scene.rootNode.addChildNode(outerRingNode)

        let innerRing = SCNTorus(ringRadius: 1.08, pipeRadius: 0.005)
        innerRing.ringSegmentCount = 64
        let innerMat = SCNMaterial()
        innerMat.lightingModel = .constant
        innerMat.diffuse.contents = Self.accentUIColor(for: sentimentDirection, alpha: isLight ? 0.32 : 0.52)
        innerRing.materials = [innerMat]
        let innerRingNode = SCNNode(geometry: innerRing)
        innerRingNode.eulerAngles = SCNVector3(Float.pi * 0.56, 0.25, -0.32)
        scene.rootNode.addChildNode(innerRingNode)
        context.coordinator.atmosphereMaterial = innerMat
        context.coordinator.lastDirection = sentimentDirection

        view.scene = scene
        view.isPlaying = !isPaused
        scene.isPaused = isPaused
        return view
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        uiView.isPlaying = false
        uiView.scene?.isPaused = true
        uiView.scene = nil
        coordinator.globeNode = nil
        coordinator.atmosphereMaterial = nil
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        if context.coordinator.lastDirection != sentimentDirection {
            context.coordinator.lastDirection = sentimentDirection
            context.coordinator.atmosphereMaterial?.diffuse.contents = Self.accentUIColor(
                for: sentimentDirection,
                alpha: isLight ? 0.32 : 0.52
            )
        }
        if uiView.scene?.isPaused != isPaused {
            uiView.scene?.isPaused = isPaused
        }
        if uiView.isPlaying == isPaused {
            uiView.isPlaying = !isPaused
        }
    }

    private static func accentUIColor(for direction: TradeDirection, alpha: CGFloat) -> UIColor {
        switch direction {
        case .long:
            return UIColor(red: 0.063, green: 0.898, blue: 0.608, alpha: alpha)
        case .short:
            return UIColor(red: 0.957, green: 0.247, blue: 0.369, alpha: alpha)
        case .neutral:
            return UIColor(red: 0.902, green: 0.745, blue: 0.408, alpha: alpha)
        }
    }

    private static func loadBundledTexture(named name: String) -> UIImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let data = try? Data(contentsOf: url),
           let img = UIImage(data: data) {
            return img
        }
        return UIImage(named: name)
    }
}

// MARK: - Complete 3D Holographic Globe + Pedestal + Live Market Sentiment HUD

public struct HolographicSentimentGlobeView: View {
    public let sentiment: MarketSentimentSnapshot
    public let palette: ConfluencePalette
    public let isExternallyPaused: Bool
    public let diameter: CGFloat

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled

    public init(
        sentiment: MarketSentimentSnapshot,
        palette: ConfluencePalette,
        isExternallyPaused: Bool = false,
        diameter: CGFloat = 172
    ) {
        self.sentiment = sentiment
        self.palette = palette
        self.isExternallyPaused = isExternallyPaused
        self.diameter = diameter
    }

    private var shouldPauseScene: Bool {
        scenePhase != .active || isExternallyPaused || reduceMotion || isLowPowerMode
    }

    private var sentimentAccent: Color {
        switch sentiment.direction {
        case .long: return palette.longEmerald
        case .short: return palette.shortCrimson
        case .neutral: return palette.champagneGold
        }
    }

    public var body: some View {
        ZStack {
            // 1. Holographic golden-emerald pedestal rings beneath the globe
            pedestalBase
                .offset(y: diameter * 0.44)

            // 2. Ambient halo behind the 3D globe
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            sentimentAccent.opacity(palette.isLight ? 0.14 : 0.26),
                            palette.champagneGold.opacity(palette.isLight ? 0.10 : 0.16),
                            .clear
                        ],
                        center: .center,
                        startRadius: diameter * 0.10,
                        endRadius: diameter * 0.62
                    )
                )
                .frame(width: diameter * 1.24, height: diameter * 1.24)
                .allowsHitTesting(false)

            // 3. Real 3D SceneKit Holographic Globe (paused offscreen/background/Reduce Motion/Low Power Mode)
            HolographicGlobeSCNView(
                isPaused: shouldPauseScene,
                isLight: palette.isLight,
                sentimentDirection: sentiment.direction
            )
            .frame(width: diameter, height: diameter)
            .allowsHitTesting(false)

            // 4. Centered Frosted Obsidian Live Market Sentiment HUD
            sentimentHUD
        }
        .frame(width: diameter * 1.12, height: diameter * 1.12)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            sentiment.hasData
                ? "Market Sentiment \(sentiment.dominantPercent) percent \(sentiment.label) across \(sentiment.sampleCount) scanned signals"
                : "Market Sentiment ready. Run a live scan to calculate sentiment."
        )
    }

    private var sentimentHUD: some View {
        let ringSize = diameter * 0.60
        let progress = sentiment.hasData
            ? max(0.08, min(1.0, Double(sentiment.dominantPercent) / 100.0))
            : 0.25

        return ZStack {
            Circle()
                .fill(palette.isLight ? palette.surface.opacity(0.90) : Color(hex: 0x06090F, opacity: 0.78))
                .frame(width: ringSize, height: ringSize)
                .shadow(color: Color.black.opacity(palette.isLight ? 0.12 : 0.55), radius: 10, y: 3)

            // Track ring
            Circle()
                .stroke(
                    palette.isLight ? palette.border : Color.white.opacity(0.12),
                    lineWidth: 2.5
                )
                .frame(width: ringSize, height: ringSize)

            // Luminous sentiment progress arc
            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    AngularGradient(
                        colors: [
                            sentimentAccent.opacity(0.35),
                            sentimentAccent,
                            palette.champagneGold
                        ],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
                )
                .rotationEffect(.degrees(125))
                .frame(width: ringSize, height: ringSize)
                .shadow(color: sentimentAccent.opacity(0.65), radius: 6)

            VStack(spacing: 1) {
                HStack(spacing: 3) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(sentimentAccent)
                    Text("Sentiment")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                }

                Text(sentiment.hasData ? "\(sentiment.dominantPercent)%" : "--%")
                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                HStack(spacing: 3) {
                    if sentiment.hasData && sentiment.direction != .neutral {
                        Image(systemName: sentiment.direction == .long ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                            .font(.system(size: 7, weight: .bold))
                    }
                    Text(sentiment.label)
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(sentimentAccent)
            }
            .padding(6)
        }
    }

    private var pedestalBase: some View {
        ZStack {
            // Vertical golden beam beneath globe
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            palette.champagneGold.opacity(palette.isLight ? 0.20 : 0.42),
                            sentimentAccent.opacity(palette.isLight ? 0.08 : 0.18),
                            .clear
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: diameter * 0.44
                    )
                )
                .frame(width: diameter * 0.88, height: 24)

            // Outer holographic ring
            Ellipse()
                .stroke(
                    LinearGradient(
                        colors: [
                            palette.champagneGold.opacity(0.75),
                            sentimentAccent.opacity(0.65),
                            palette.champagneGold.opacity(0.45)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 1.25
                )
                .frame(width: diameter * 0.82, height: 18)

            // Inner glowing disc ring
            Ellipse()
                .stroke(palette.champagneGold.opacity(0.48), lineWidth: 0.9)
                .frame(width: diameter * 0.56, height: 11)
        }
        .allowsHitTesting(false)
    }
}
