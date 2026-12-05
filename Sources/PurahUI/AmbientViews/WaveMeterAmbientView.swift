// Sources/PurahUI/AmbientViews/WaveMeterAmbientView.swift
import SwiftUI
import AppKit
import PurahCore

public struct WaveMeterAmbientView: View {
    public var style: MusicRailStyle
    public var subStyle: DynamicWaveformSubStyle
    public var track: MusicTrackInfo
    public var progress: Double
    public var samples: [Double]
    public var isPlaying: Bool
    public var isAnimated: Bool
    public var accentColor: Color
    public var height: CGFloat
    public var barWidth: CGFloat = 8.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(
        style: MusicRailStyle = .dynamicWaveform,
        subStyle: DynamicWaveformSubStyle = .neonVUTower,
        track: MusicTrackInfo = MusicTrackInfo(),
        progress: Double = 0.0,
        samples: [Double] = [],
        isPlaying: Bool,
        isAnimated: Bool = true,
        accentColor: Color? = nil,
        height: CGFloat = 80.0,
        barWidth: CGFloat = 8.0
    ) {
        self.style = style
        self.subStyle = subStyle
        self.track = track
        self.progress = progress
        self.samples = samples
        self.isPlaying = isPlaying
        self.isAnimated = isAnimated
        self.accentColor = accentColor ?? ThemeManager.shared.palette.primaryAccent
        self.height = height
        self.barWidth = barWidth
    }

    public init(
        progress: Double = 0.0,
        samples: [Double] = [],
        isPlaying: Bool,
        isAnimated: Bool = true,
        accentColor: Color? = nil,
        height: CGFloat = 80.0,
        barWidth: CGFloat = 8.0
    ) {
        self.init(
            style: .dynamicWaveform,
            subStyle: .neonVUTower,
            track: MusicTrackInfo(),
            progress: progress,
            samples: samples,
            isPlaying: isPlaying,
            isAnimated: isAnimated,
            accentColor: accentColor,
            height: height,
            barWidth: barWidth
        )
    }

    public init(
        samples: [Double],
        isPlaying: Bool,
        isAnimated: Bool = true,
        accentColor: Color? = nil,
        height: CGFloat = 80.0,
        barWidth: CGFloat = 8.0
    ) {
        self.init(
            style: .dynamicWaveform,
            subStyle: .neonVUTower,
            track: MusicTrackInfo(),
            progress: 0.0,
            samples: samples,
            isPlaying: isPlaying,
            isAnimated: isAnimated,
            accentColor: accentColor,
            height: height,
            barWidth: barWidth
        )
    }

    public var body: some View {
        let totalH = max(height, 40.0)
        let barW: CGFloat = max(barWidth, 4.0)
        let initialProgress = currentContinuousProgress(at: Date())

        Group {
            switch style {
            case .minimalist:
                Capsule()
                    .fill(accentColor.opacity(isPlaying ? 0.90 : 0.45))
                    .frame(width: barW, height: totalH)

            case .smoothProgress:
                SmoothProgressLayerView(
                    accentColor: accentColor,
                    progress: initialProgress,
                    duration: track.durationSeconds,
                    playbackRate: track.playbackRate,
                    isPlaying: isPlaying,
                    reduceMotion: reduceMotion,
                    width: barW,
                    height: totalH
                )
                .frame(width: barW, height: totalH)

            case .dynamicWaveform:
                switch subStyle {
                case .neonVUTower:
                    WaveMeterLayerView(
                        mode: .neonVUTower,
                        accentColor: accentColor,
                        progress: initialProgress,
                        duration: track.durationSeconds,
                        playbackRate: track.playbackRate,
                        isPlaying: isPlaying,
                        isAnimated: isAnimated,
                        reduceMotion: reduceMotion,
                        isDark: colorScheme == .dark,
                        width: barW,
                        height: totalH
                    )
                    .frame(width: barW, height: totalH)

                case .auroraWave:
                    WaveMeterLayerView(
                        mode: .auroraWave,
                        accentColor: accentColor,
                        progress: initialProgress,
                        duration: track.durationSeconds,
                        playbackRate: track.playbackRate,
                        isPlaying: isPlaying,
                        isAnimated: isAnimated,
                        reduceMotion: reduceMotion,
                        isDark: colorScheme == .dark,
                        width: barW,
                        height: totalH
                    )
                    .frame(width: barW, height: totalH)
                }
            }
        }
    }

    private func currentContinuousProgress(at date: Date) -> Double {
        let elapsed = isPlaying ? max(date.timeIntervalSince(track.lastUpdated), 0.0) : 0.0
        let effectiveRate = track.playbackRate > 0 ? track.playbackRate : (isPlaying ? 1.0 : 0.0)
        let currentPos = track.currentPositionSeconds + (elapsed * effectiveRate)
        if track.durationSeconds > 0 {
            return min(max(currentPos / track.durationSeconds, 0.0), 1.0)
        }
        return min(max(progress, 0.0), 1.0)
    }
}

enum WaveMeterLayerMode {
    case neonVUTower
    case auroraWave
}

/// CADisplayLink retains its target; a weak proxy breaks the cycle between the
/// link and the view that owns it.
@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var owner: WaveMeterLayerNSView?

    @objc func step(_ link: CADisplayLink) {
        owner?.handleDisplayLink(link)
    }
}

private struct SmoothProgressLayerView: NSViewRepresentable {
    let accentColor: Color
    let progress: Double
    let duration: Double
    let playbackRate: Double
    let isPlaying: Bool
    let reduceMotion: Bool
    let width: CGFloat
    let height: CGFloat

    func makeNSView(context: Context) -> SmoothProgressLayerNSView {
        SmoothProgressLayerNSView()
    }

    func updateNSView(_ nsView: SmoothProgressLayerNSView, context: Context) {
        nsView.apply(
            accentColor: accentColor,
            progress: progress,
            duration: duration,
            playbackRate: playbackRate,
            isPlaying: isPlaying,
            reduceMotion: reduceMotion,
            width: width,
            height: height
        )
    }

    static func dismantleNSView(_ nsView: SmoothProgressLayerNSView, coordinator: ()) {
        nsView.stop()
    }
}

final class SmoothProgressLayerNSView: NSView {
    private let trackLayer = CALayer()
    private let fillLayer = CAGradientLayer()
    private let playheadLayer = CALayer()

    override var isFlipped: Bool { true }

    var playheadOriginY: CGFloat { playheadLayer.frame.origin.y }
    var fillLayerBoundsHeight: CGFloat { fillLayer.bounds.height }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.isGeometryFlipped = true
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(fillLayer)
        layer?.addSublayer(playheadLayer)
        // With `isFlipped == true` (y = 0 at TOP, y = height at BOTTOM),
        // anchor the fill at the bottom edge so progress grows strictly UPWARD.
        fillLayer.anchorPoint = CGPoint(x: 0.5, y: 1.0)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func apply(
        accentColor: Color,
        progress: Double,
        duration: Double,
        playbackRate: Double,
        isPlaying: Bool,
        reduceMotion: Bool,
        width: CGFloat,
        height: CGFloat
    ) {
        guard width > 0, height > 0 else { return }
        let accent = NSColor(accentColor).cgColor
        let current = min(max(progress, 0), 1)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        trackLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        trackLayer.cornerRadius = width / 2
        trackLayer.backgroundColor = NSColor(accentColor).withAlphaComponent(0.15).cgColor

        // Never assign `.frame` on a layer with a non-identity transform; use bounds + position.
        fillLayer.removeAnimation(forKey: "progress")
        playheadLayer.removeAnimation(forKey: "playhead")

        fillLayer.transform = CATransform3DIdentity
        fillLayer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        fillLayer.position = CGPoint(x: width / 2, y: height)
        fillLayer.cornerRadius = width / 2
        fillLayer.colors = [accent.copy(alpha: 0.85) ?? accent, accent]
        fillLayer.startPoint = CGPoint(x: 0.5, y: 0)
        fillLayer.endPoint = CGPoint(x: 0.5, y: 1)

        let startScale = max(current, 0.001)
        fillLayer.transform = CATransform3DMakeScale(1, startScale, 1)

        // Bottom-to-top playhead: progress 0 -> y = height (bottom), progress 1 -> y = 0 (top).
        let playheadY = (1.0 - current) * height
        playheadLayer.frame = CGRect(
            x: 0,
            y: min(max(playheadY - 1.25, 0), max(height - 2.5, 0)),
            width: width,
            height: 2.5
        )
        playheadLayer.cornerRadius = 1.25
        playheadLayer.backgroundColor = NSColor.white.cgColor

        if isPlaying && !reduceMotion {
            let rate = playbackRate > 0 ? playbackRate : 1.0
            let remainingSeconds = duration > 0
                ? max((1 - current) * duration / rate, 0.01)
                : 0.0
            if remainingSeconds > 0 {
                let fillAnimation = CABasicAnimation(keyPath: "transform.scale.y")
                fillAnimation.fromValue = startScale
                fillAnimation.toValue = 1.0
                fillAnimation.duration = remainingSeconds
                fillAnimation.timingFunction = CAMediaTimingFunction(name: .linear)
                fillLayer.add(fillAnimation, forKey: "progress")

                let playheadAnimation = CABasicAnimation(keyPath: "position.y")
                playheadAnimation.fromValue = playheadY
                playheadAnimation.toValue = 1.25
                playheadAnimation.duration = remainingSeconds
                playheadAnimation.timingFunction = CAMediaTimingFunction(name: .linear)
                playheadLayer.add(playheadAnimation, forKey: "playhead")
            }
        }

        CATransaction.commit()
    }

    func stop() {
        fillLayer.removeAllAnimations()
        playheadLayer.removeAllAnimations()
    }
}

private struct WaveMeterLayerView: NSViewRepresentable {
    let mode: WaveMeterLayerMode
    let accentColor: Color
    let progress: Double
    let duration: Double
    let playbackRate: Double
    let isPlaying: Bool
    let isAnimated: Bool
    let reduceMotion: Bool
    let isDark: Bool
    let width: CGFloat
    let height: CGFloat

    func makeNSView(context: Context) -> WaveMeterLayerNSView {
        WaveMeterLayerNSView()
    }

    func updateNSView(_ nsView: WaveMeterLayerNSView, context: Context) {
        nsView.apply(
            mode: mode,
            accentColor: accentColor,
            progress: progress,
            duration: duration,
            playbackRate: playbackRate,
            isPlaying: isPlaying,
            isAnimated: isAnimated,
            reduceMotion: reduceMotion,
            isDark: isDark,
            width: width,
            height: height
        )
    }

    static func dismantleNSView(_ nsView: WaveMeterLayerNSView, coordinator: ()) {
        nsView.stop()
    }
}

final class WaveMeterLayerNSView: NSView {
    private static let crimson = NSColor(srgbRed: 1.0, green: 0.0, blue: 0.333, alpha: 1).cgColor
    private static let pink = NSColor(srgbRed: 1.0, green: 0.216, blue: 0.373, alpha: 1).cgColor
    private static let amber = NSColor(srgbRed: 1.0, green: 0.624, blue: 0.039, alpha: 1).cgColor
    private static let cyan = NSColor(srgbRed: 0.0, green: 0.961, blue: 0.831, alpha: 1).cgColor
    private static let aurora = [
        NSColor(srgbRed: 1.0, green: 0.0, blue: 0.478, alpha: 1).cgColor,
        NSColor(srgbRed: 1.0, green: 0.306, blue: 0.314, alpha: 1).cgColor,
        NSColor(srgbRed: 0.976, green: 0.831, blue: 0.137, alpha: 1).cgColor
    ]

    private let trackLayer = CALayer()
    private let playheadLayer = CALayer()
    private let auroraGradient = CAGradientLayer()
    private let auroraMask = CAShapeLayer()
    private var neonBlocks: [CALayer] = []
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var mode: WaveMeterLayerMode = .neonVUTower
    private var accentColor: Color = Color(hex: "#FF2D55")
    private var progress: Double = 0
    private var duration: Double = 0
    private var playbackRate: Double = 1
    private var isPlaying = false
    private var isAnimated = false
    private var reduceMotion = false
    private var isDark = true
    private var width: CGFloat = 8
    private var height: CGFloat = 80
    private var blockCount = 0
    private var anchorPositionSeconds: Double = 0
    private var anchorTime: TimeInterval = 0
    private var lastRenderTime: TimeInterval = 0
    private var displayedEnergy: Double = 0
    private var peakHoldBlock: Double = -1
    private var peakHoldRemaining: TimeInterval = 0
    private var neonBaseColors: [CGColor] = []
    private let displayLinkProxy = DisplayLinkProxy()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        displayLinkProxy.owner = self
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.isGeometryFlipped = true
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(auroraGradient)
        auroraGradient.mask = auroraMask
        layer?.addSublayer(playheadLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopDisplayLink()
        } else {
            updateDisplayLink()
        }
    }

    func apply(
        mode: WaveMeterLayerMode,
        accentColor: Color,
        progress: Double,
        duration: Double,
        playbackRate: Double,
        isPlaying: Bool,
        isAnimated: Bool,
        reduceMotion: Bool,
        isDark: Bool,
        width: CGFloat,
        height: CGFloat
    ) {
        let geometryChanged = self.mode != mode
            || abs(self.width - width) > 0.5
            || abs(self.height - height) > 0.5
            || self.blockCount != neonBlockCount(for: height)
        self.mode = mode
        self.accentColor = accentColor
        self.progress = min(max(progress, 0), 1)
        self.duration = duration
        self.playbackRate = playbackRate
        self.isPlaying = isPlaying
        self.isAnimated = isAnimated
        self.reduceMotion = reduceMotion
        self.isDark = isDark
        self.width = width
        self.height = height
        self.anchorPositionSeconds = self.progress * max(duration, 0)
        self.anchorTime = CACurrentMediaTime()

        if geometryChanged {
            rebuildLayers()
        }
        updateDisplayLink()
        renderFrame(at: CACurrentMediaTime(), forceStatic: !isAnimated || !isPlaying || reduceMotion)
    }

    private func neonBlockCount(for height: CGFloat) -> Int {
        max(Int((height - 4.0) / 11.0), 8)
    }

    private func rebuildLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.frame = CGRect(x: 0, y: 0, width: width, height: height)
        layer?.cornerRadius = width / 2

        trackLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        trackLayer.cornerRadius = width / 2
        trackLayer.backgroundColor = NSColor(accentColor).withAlphaComponent(mode == .neonVUTower ? (isDark ? 0.06 : 0.09) : 0.12).cgColor

        for block in neonBlocks {
            block.removeFromSuperlayer()
        }
        neonBlocks.removeAll(keepingCapacity: true)
        neonBaseColors.removeAll(keepingCapacity: true)
        blockCount = neonBlockCount(for: height)
        if mode == .neonVUTower {
            let stepH: CGFloat = 8.0
            let gap: CGFloat = 3.0
            let bottomInset: CGFloat = 2.0
            for i in 0..<blockCount {
                let block = CALayer()
                // `isFlipped == true`: y = 0 is TOP, y = height is BOTTOM.
                // Index 0 sits flush at the bottom and grows strictly UPWARD toward y = 0.
                let y = height - bottomInset - CGFloat(i + 1) * stepH - CGFloat(i) * gap
                block.frame = CGRect(x: 1.0, y: y, width: max(width - 2.0, 1.0), height: stepH)
                block.cornerRadius = 2.5
                let ratio = Double(i) / Double(max(blockCount, 1))
                let lit: CGColor
                if ratio < 0.35 { lit = Self.crimson }
                else if ratio < 0.70 { lit = Self.pink }
                else if ratio < 0.88 { lit = Self.amber }
                else { lit = Self.cyan }
                block.backgroundColor = lit
                block.opacity = 0.16
                neonBaseColors.append(lit)
                neonBlocks.append(block)
                layer?.addSublayer(block)
            }
        }

        auroraGradient.frame = CGRect(x: 0, y: 0, width: width, height: height)
        auroraGradient.colors = Self.aurora
        auroraGradient.startPoint = CGPoint(x: 0.5, y: 0)
        auroraGradient.endPoint = CGPoint(x: 0.5, y: 1)
        auroraGradient.cornerRadius = width / 2
        auroraGradient.isHidden = mode != .auroraWave
        auroraMask.frame = auroraGradient.bounds
        auroraMask.fillColor = NSColor.white.cgColor
        auroraMask.strokeColor = nil

        playheadLayer.frame = CGRect(x: 0, y: 0, width: width, height: 2)
        playheadLayer.cornerRadius = 1
        playheadLayer.backgroundColor = NSColor.white.cgColor
        playheadLayer.isHidden = false
        CATransaction.commit()
    }

    private func updateDisplayLink() {
        let shouldRun = isAnimated && isPlaying && !reduceMotion
        guard shouldRun, window != nil, !isTestingEnvironment else {
            stopDisplayLink()
            return
        }
        if displayLink == nil {
            let link = displayLink(target: displayLinkProxy, selector: #selector(DisplayLinkProxy.step(_:)))
            // Adaptive 60–120Hz ProMotion refresh: pure CALayer mutations avoid SwiftUI invalidation
            // while keeping the audio meter silky smooth on 120Hz displays.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        displayLink?.isPaused = false
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    /// Tears the display link down from outside the view hierarchy
    /// (`dismantleNSView`) — SwiftUI can drop the representable while a link
    /// still holds its (weak-proxied) target.
    func stop() {
        stopDisplayLink()
    }

    var isDisplayLinkRunning: Bool { displayLink != nil }
    var neonBlockFrames: [CGRect] { neonBlocks.map(\.frame) }

    @objc fileprivate func handleDisplayLink(_ link: CADisplayLink) {
        renderFrame(at: link.timestamp, forceStatic: false)
    }

    private func renderFrame(at time: TimeInterval, forceStatic: Bool) {
        guard width > 0, height > 0 else { return }
        let current = forceStatic ? progress : liveProgress(at: time)
        // Bottom-to-top playhead matches the bottom-up VU tower and all rail gauges.
        let playheadY = CGFloat(1.0 - current) * height

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLayer.frame = CGRect(
            x: 0,
            y: min(max(playheadY - 1, 0), max(height - 2, 0)),
            width: width,
            height: 2
        )

        let dt: TimeInterval
        if lastRenderTime > 0 && time > lastRenderTime {
            dt = min(time - lastRenderTime, 0.10)
        } else {
            dt = 1.0 / 60.0
        }
        lastRenderTime = time

        let snapshot = SystemAudioLiveMonitor.shared.consumeDisplaySnapshot()

        if mode == .neonVUTower {
            if snapshot.hasLiveAudio {
                let targetEnergy = min(max(
                    Double(snapshot.bass) * 0.42
                        + Double(snapshot.vocal) * 0.38
                        + Double(snapshot.level) * 0.20
                        + Double(snapshot.beat) * 0.44,
                    0.06
                ), 1.0)
                if forceStatic {
                    displayedEnergy = targetEnergy
                } else if targetEnergy >= displayedEnergy {
                    // Frame-rate independent fast punch upward (~22ms attack at 60Hz or 120Hz)
                    let alpha = 1.0 - exp(-dt / 0.022)
                    displayedEnergy += (targetEnergy - displayedEnergy) * alpha
                } else {
                    // Frame-rate independent smooth gravity release (~140ms fall)
                    let alpha = 1.0 - exp(-dt / 0.140)
                    displayedEnergy += (targetEnergy - displayedEnergy) * alpha
                }
            } else if isPlaying {
                let beatPeriod = 0.50
                let phase = (time.truncatingRemainder(dividingBy: beatPeriod) / beatPeriod)
                let kick = exp(-phase * 4.5)
                let groove = sin(time * 2.4) * 0.12 + 0.30
                let fallback = min(max(groove + kick * 0.32, 0.12), 0.88)
                if forceStatic {
                    displayedEnergy = fallback
                } else {
                    let alpha = 1.0 - exp(-dt / 0.045)
                    displayedEnergy += (fallback - displayedEnergy) * alpha
                }
            } else {
                displayedEnergy = 0
                peakHoldBlock = -1
                peakHoldRemaining = 0
            }

            let litLevel = isPlaying ? displayedEnergy * Double(blockCount) : 0.0
            let topLit = litLevel - 1.0
            if isPlaying && litLevel >= 0.5 {
                if forceStatic || topLit >= peakHoldBlock {
                    peakHoldBlock = topLit
                    peakHoldRemaining = 0.18
                } else if peakHoldRemaining > 0 {
                    peakHoldRemaining = max(peakHoldRemaining - dt, 0)
                } else {
                    peakHoldBlock = max(peakHoldBlock - dt * 10.0, -1.0)
                }
            } else {
                peakHoldBlock = -1
                peakHoldRemaining = 0
            }
            let peakIdx = isPlaying && peakHoldBlock >= 1.0
                ? min(Int(round(peakHoldBlock)), blockCount - 1)
                : -1

            let fullW = max(width - 0.8, 1.0)
            let dimW = max(width - 1.6, 1.0)
            for (i, block) in neonBlocks.enumerated() {
                let isPeakCap = (i == peakIdx)
                let baseColor = i < neonBaseColors.count ? neonBaseColors[i] : Self.crimson
                let blockProgress = min(max(litLevel - Double(i), 0.0), 1.0)

                if isPeakCap {
                    block.backgroundColor = NSColor.white.cgColor
                    block.opacity = 1.0
                    block.frame.size.width = fullW
                } else {
                    block.backgroundColor = baseColor
                    // Smooth fractional frontier opacity eliminates discrete step-jumping at 60-120Hz
                    block.opacity = Float(0.16 + 0.84 * blockProgress)
                    block.frame.size.width = dimW + (fullW - dimW) * CGFloat(blockProgress)
                }
                block.frame.origin.x = (width - block.frame.width) / 2
            }
        } else {
            let livePeak = Double(snapshot.level)
            let liveBass = Double(snapshot.bass)
            let liveVocal = Double(snapshot.vocal)
            let liveBeat = Double(snapshot.beat)
            let active = snapshot.hasLiveAudio || isPlaying
            let steps = 40
            let dy = height / CGFloat(steps)
            let centerX = width / 2
            let path = CGMutablePath()
            var right: [CGPoint] = []
            var left: [CGPoint] = []
            for i in 0...steps {
                let y = CGFloat(i) * dy
                // ny = 0 at TOP, ny = 1 at BOTTOM (`isFlipped == true`)
                let ny = Double(y / height)
                let bandBoost: Double
                if snapshot.hasLiveAudio {
                    // Bottom swells with kick/bass, middle swells with vocals, top responds to overall level
                    let bassWeight = max(0.0, (ny - 0.45) / 0.55)
                    let vocalWeight = max(0.0, 1.0 - abs(ny - 0.50) * 2.4)
                    bandBoost = 1.0 + livePeak * 0.7 + liveBass * bassWeight * 1.1 + liveVocal * vocalWeight * 1.0 + liveBeat * 0.65
                } else {
                    bandBoost = active ? 1.15 : 1.0
                }
                let wave = active
                    ? (sin(ny * 8.0 + time * 5.0) * 0.45 + cos(ny * 16.0 - time * 3.2) * 0.25 + 0.75)
                    : (sin(ny * 7.0) * 0.25 + 0.5)
                let halfW = min(max(CGFloat(wave * bandBoost) * 1.6, 1.2), width / 2 - 0.5)
                right.append(CGPoint(x: centerX + halfW, y: y))
                left.append(CGPoint(x: centerX - halfW, y: y))
            }
            if let first = right.first {
                path.move(to: first)
                for point in right.dropFirst() { path.addLine(to: point) }
                for point in left.reversed() { path.addLine(to: point) }
                path.closeSubpath()
            }
            auroraMask.path = path
        }
        CATransaction.commit()
    }

    private func liveProgress(at time: TimeInterval) -> Double {
        guard isPlaying, duration > 0 else { return progress }
        let rate = playbackRate > 0 ? playbackRate : 1.0
        let elapsed = max(time - anchorTime, 0)
        let positionSeconds = anchorPositionSeconds + elapsed * rate
        return min(max(positionSeconds / duration, 0), 1)
    }

    private var isTestingEnvironment: Bool {
        NSClassFromString("XCTest") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains(where: {
                $0.contains("swiftpm-testing-helper") || $0.contains("xctest")
            })
    }
}
