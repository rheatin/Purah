// Sources/PurahUI/Common/PurahSegmentGaugeBarView.swift
import SwiftUI
import PurahCore

/// Renders tactile surface finish over an 8pt edge rail bar according to
/// the active theme's `PurahThemeRailFinish` without altering hit testing.
public struct PurahRailFinishOverlay: View {
    public let finish: PurahThemeRailFinish
    public let barWidth: CGFloat
    public let cornerRadius: CGFloat
    public let tintColor: Color

    @Environment(\.colorScheme) private var colorScheme

    public init(
        finish: PurahThemeRailFinish,
        barWidth: CGFloat,
        cornerRadius: CGFloat,
        tintColor: Color
    ) {
        self.finish = finish
        self.barWidth = barWidth
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = (colorScheme == .dark)

        ZStack {
            switch finish {
            case .glassSheath:
                // Specular refractive glass sheath over luminous inner core
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(isDark ? 0.34 : 0.56), location: 0.0),
                        .init(color: Color.white.opacity(isDark ? 0.08 : 0.14), location: 0.36),
                        .init(color: Color.clear, location: 0.65),
                        .init(color: Color.black.opacity(isDark ? 0.16 : 0.08), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.42 : 0.72),
                            Color.white.opacity(isDark ? 0.14 : 0.24)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )

            case .machinedMetal:
                // Chamfered CNC anodized metal bar with brushed gradient + razor top catchlight
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.20), location: 0.0),
                        .init(color: Color.white.opacity(isDark ? 0.22 : 0.32), location: 0.28),
                        .init(color: Color.clear, location: 0.62),
                        .init(color: Color.black.opacity(0.24), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.45), location: 0.0),
                        .init(color: Color.clear, location: 0.08),
                        .init(color: Color.black.opacity(0.26), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                shape.strokeBorder(Color.white.opacity(isDark ? 0.18 : 0.34), lineWidth: 0.7)

            case .etchedRunes:
                // Mineral slate bar with inner luminous conduit & horizontal micro-notches
                Canvas { context, size in
                    let midX = size.width * 0.5
                    var core = Path()
                    core.move(to: CGPoint(x: midX, y: 4))
                    core.addLine(to: CGPoint(x: midX, y: max(4, size.height - 4)))
                    context.stroke(
                        core,
                        with: .color(Color.white.opacity(isDark ? 0.38 : 0.50)),
                        style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
                    )

                    if size.height >= 24 {
                        let midY = size.height * 0.5
                        var tickYs: [CGFloat] = [midY]
                        var offset: CGFloat = 14
                        while (midY - offset) >= 6 && (midY + offset) <= (size.height - 6) {
                            tickYs.append(midY - offset)
                            tickYs.append(midY + offset)
                            offset += 14
                        }
                        for y in tickYs.sorted() {
                            var tick = Path()
                            tick.move(to: CGPoint(x: 1.5, y: y))
                            tick.addLine(to: CGPoint(x: max(2.5, size.width - 1.5), y: y))
                            context.stroke(
                                tick,
                                with: .color(Color.black.opacity(isDark ? 0.36 : 0.22)),
                                style: StrokeStyle(lineWidth: 0.7)
                            )
                        }
                    }
                }
                shape.strokeBorder(tintColor.opacity(0.45), lineWidth: 0.75)

            case .paperBookmark:
                // Warm matte bookmark ribbon with crisp highlight fold + paper edge shadow
                LinearGradient(
                    stops: [
                        .init(color: Color(hex: "#FFFDF8").opacity(0.42), location: 0.0),
                        .init(color: Color.clear, location: 0.25),
                        .init(color: Color(hex: "#524634").opacity(0.18), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                shape.strokeBorder(Color(hex: "#524634").opacity(0.26), lineWidth: 0.75)

            case .moldedSilicone:
                // Pillowed 3D rounded elastomer ridge: soft highlight along top/leading,
                // cylindrical gradient across width, soft dark crease along bottom/trailing.
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(isDark ? 0.22 : 0.48), location: 0.0),
                        .init(color: Color.white.opacity(isDark ? 0.06 : 0.16), location: 0.30),
                        .init(color: Color.clear, location: 0.60),
                        .init(color: Color.black.opacity(isDark ? 0.34 : 0.18), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(isDark ? 0.24 : 0.50), location: 0.0),
                        .init(color: Color.clear, location: 0.14),
                        .init(color: Color.clear, location: 0.84),
                        .init(color: Color.black.opacity(isDark ? 0.28 : 0.16), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.18 : 0.55),
                            Color.black.opacity(isDark ? 0.32 : 0.16)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

/// One filled channel of a `PurahSegmentGaugeBarView`.
///
/// `ratio` is the fraction of the bar height that the channel fills; it is
/// clamped on init so callers can pass raw telemetry without sanitising.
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
///
/// One segment reproduces the classic single-metric rail bar (Vitals' composite
/// bar, a decomposed chip's gauged indicator). Several segments split the bar
/// into equal-width channels so a single pod can show multiple metrics at a
/// glance without widening the rail.
///
/// An empty `segments` array draws the track alone — useful for chips that keep
/// a tinted rail without a metric behind it.
public struct PurahSegmentGaugeBarView: View {
    public var segments: [PurahGaugeSegment]
    /// Gap between channels. Ignored when there is a single segment.
    public var spacing: CGFloat
    public var barWidth: CGFloat
    public var height: CGFloat
    /// Unfilled portion of the bar. Pass `tint.opacity(0.25)` for the classic
    /// look, or a state colour for decomposed chips.
    public var trackColor: Color
    /// Smallest visible fill so a near-zero metric still reads as "present".
    /// Pass `0` to draw nothing at all when the ratio is zero.
    public var minimumVisibleFill: CGFloat

    public init(
        segments: [PurahGaugeSegment],
        spacing: CGFloat = 2.0,
        barWidth: CGFloat = 8.0,
        height: CGFloat = 80.0,
        trackColor: Color = Color.primary.opacity(0.1),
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
        let dominantColor = segments.first?.color ?? trackColor

        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: trackRadius)
                .fill(trackColor)

            if segments.isEmpty {
                PurahRailFinishOverlay(
                    finish: tokens.railFinish,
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
                                    finish: tokens.railFinish,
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
