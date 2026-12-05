// Sources/PurahUI/Common/PurahSegmentGaugeBarView.swift
import SwiftUI
import PurahCore

/// Renders tactile surface finish over an edge rail bar strictly from
/// `tokens.surfaceSpec.railBar` plus any pluggable `PurahSurfaceCustomChromeLayer`
/// for `.railBar`, with zero style-specific branching and zero hit-testing.
public struct PurahRailFinishOverlay: View {
    public let tokens: PurahSurfaceTokens
    public let barWidth: CGFloat
    public let cornerRadius: CGFloat
    public let tintColor: Color
    public let edge: ScreenEdge?

    public init(
        tokens: PurahSurfaceTokens,
        barWidth: CGFloat,
        cornerRadius: CGFloat,
        tintColor: Color,
        edge: ScreenEdge? = nil
    ) {
        self.tokens = tokens
        self.barWidth = barWidth
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor
        self.edge = edge
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = tokens.isDark
        let railSpec = tokens.surfaceSpec.railBar
        let hasCustomRailChrome = PurahSurfaceChromePolicy.activeChromeMode(tokens: tokens, slot: .railBar) != nil
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .railBar)
        let skipsStroke = PurahSurfaceChromePolicy.skipsParametricStrokes(tokens: tokens, slot: .railBar)

        ZStack {
            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .railBar,
                placement: .underlay,
                cornerRadius: cornerRadius,
                edge: edge,
                accentColor: tintColor,
                surfaceFillHex: tintColor.toHex()
            )

            if !replacesAll {
                // 1. Horizontal cylindrical/bezel light-to-shadow sheen
                if railSpec.leadingHighlightOpacity > 0.001 || railSpec.trailingShadowOpacity > 0.001 {
                    let leadAlpha = railSpec.leadingHighlightOpacity * (isDark ? 0.75 : 1.0)
                    let trailAlpha = railSpec.trailingShadowOpacity * (isDark ? 1.15 : 0.80)
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(min(1.0, leadAlpha)), location: 0.0),
                            .init(color: Color.white.opacity(min(1.0, leadAlpha * 0.25)), location: 0.34),
                            .init(color: Color.clear, location: 0.62),
                            .init(color: Color.black.opacity(min(1.0, trailAlpha)), location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }

                // 2. Vertical inner pillow highlight & bottom roll-off
                if railSpec.innerPillowHighlightOpacity > 0.001 {
                    let pillowAlpha = railSpec.innerPillowHighlightOpacity * (isDark ? 0.65 : 1.0)
                    let bottomAlpha = railSpec.trailingShadowOpacity * (isDark ? 1.0 : 0.65)
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(min(1.0, pillowAlpha)), location: 0.0),
                            .init(color: Color.clear, location: 0.16),
                            .init(color: Color.clear, location: 0.84),
                            .init(color: Color.black.opacity(min(1.0, bottomAlpha)), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

                // 3. Optional parametric center crease and caliper ticks (for JSON-only themes without custom renderer)
                if !hasCustomRailChrome
                    && (railSpec.centerCreaseOpacity > 0.001 || (railSpec.tickInterval > 0 && railSpec.tickOpacity > 0.001)) {
                    Canvas { graphics, size in
                        if railSpec.centerCreaseOpacity > 0.001 && size.height > 8 {
                            let midX = size.width * 0.5
                            var core = Path()
                            core.move(to: CGPoint(x: midX, y: 4))
                            core.addLine(to: CGPoint(x: midX, y: max(4, size.height - 4)))
                            graphics.stroke(
                                core,
                                with: .color(Color.white.opacity(railSpec.centerCreaseOpacity)),
                                style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
                            )
                        }
                        if railSpec.tickInterval > 2.0 && railSpec.tickOpacity > 0.001 && size.height >= 24 {
                            let midY = size.height * 0.5
                            var tickYs: [CGFloat] = [midY]
                            var offset = railSpec.tickInterval
                            while (midY - offset) >= 6 && (midY + offset) <= (size.height - 6) {
                                tickYs.append(midY - offset)
                                tickYs.append(midY + offset)
                                offset += railSpec.tickInterval
                            }
                            for y in tickYs.sorted() {
                                var tick = Path()
                                tick.move(to: CGPoint(x: 1.5, y: y))
                                tick.addLine(to: CGPoint(x: max(2.5, size.width - 1.5), y: y))
                                graphics.stroke(
                                    tick,
                                    with: .color(Color.black.opacity(railSpec.tickOpacity)),
                                    style: StrokeStyle(lineWidth: 0.7)
                                )
                            }
                        }
                    }
                }

                // 4. Parametric specular/contact perimeter rim
                if !skipsStroke && !hasCustomRailChrome {
                    let topRimAlpha = min(1.0, max(0.14, railSpec.innerPillowHighlightOpacity * (isDark ? 0.90 : 1.25)))
                    let bottomRimAlpha = min(1.0, max(0.10, railSpec.trailingShadowOpacity * (isDark ? 1.05 : 0.75)))
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(topRimAlpha),
                                Color.black.opacity(bottomRimAlpha)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                }
            }

            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .railBar,
                placement: .overlay,
                cornerRadius: cornerRadius,
                edge: edge,
                accentColor: tintColor,
                surfaceFillHex: tintColor.toHex()
            )
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

/// One filled channel of a `PurahSegmentGaugeBarView`.
public struct PurahGaugeSegment: Identifiable, Sendable {
    public let id: String
    public var ratio: Double
    public var color: Color
    public var isAlerting: Bool

    public init(id: String = UUID().uuidString, ratio: Double, color: Color, isAlerting: Bool = false) {
        self.id = id
        self.ratio = min(max(ratio, 0.0), 1.0)
        self.color = color
        self.isAlerting = isAlerting
    }
}

/// Vertical rail-bar gauge: a rounded track with one or more filled channels
/// growing from the bottom edge.
public struct PurahSegmentGaugeBarView: View {
    public var segments: [PurahGaugeSegment]
    public var spacing: CGFloat
    public var barWidth: CGFloat
    public var height: CGFloat
    public var trackColor: Color?
    public var minimumVisibleFill: CGFloat

    public init(
        segments: [PurahGaugeSegment],
        spacing: CGFloat = 2.0,
        barWidth: CGFloat = 8.0,
        height: CGFloat = 80.0,
        trackColor: Color? = nil,
        minimumVisibleFill: CGFloat = 4.0
    ) {
        self.segments = segments
        self.spacing = max(spacing, 0)
        self.barWidth = max(barWidth, 1.0)
        self.height = max(height, 1.0)
        self.trackColor = trackColor
        self.minimumVisibleFill = max(minimumVisibleFill, 0)
    }

    @Environment(\.colorScheme) private var colorScheme

    public var body: some View {
        let trackRadius = min(barWidth / 2, 4)
        let channelCount = max(segments.count, 1)
        let channelWidth = max((barWidth - spacing * CGFloat(channelCount - 1)) / CGFloat(channelCount), 1.0)
        let channelRadius = min(channelWidth / 2, 4)
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let resolvedTrack = trackColor ?? tokens.hudPrimaryInk.opacity(0.1)
        let dominantColor = segments.first?.color ?? resolvedTrack

        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: trackRadius)
                .fill(resolvedTrack)

            if segments.isEmpty {
                PurahRailFinishOverlay(
                    tokens: tokens,
                    barWidth: barWidth,
                    cornerRadius: trackRadius,
                    tintColor: dominantColor
                )
                .frame(width: barWidth, height: height)
            } else {
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(segments) { segment in
                        let segHeight = fillHeight(for: segment.ratio)
                        RoundedRectangle(cornerRadius: channelRadius)
                            .fill(segment.color)
                            .overlay(
                                PurahRailFinishOverlay(
                                    tokens: tokens,
                                    barWidth: channelWidth,
                                    cornerRadius: channelRadius,
                                    tintColor: segment.color
                                )
                            )
                            .frame(height: segHeight)
                            .modifier(OptionalGlow(color: segment.color, enabled: segment.isAlerting))
                    }
                }
            }
        }
        .frame(width: barWidth, height: height, alignment: .bottom)
    }

    private func fillHeight(for ratio: Double) -> CGFloat {
        max(height * CGFloat(ratio), minimumVisibleFill)
    }
}
