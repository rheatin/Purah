import SwiftUI

struct RoundedBevelHighlight: View {
    let radius: CGFloat
    var highlightColor: Color = .white
    var strength: Double = 1.0

    var body: some View {
        let clamped = min(max(strength, 0.0), 1.0)
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .trim(from: 0, to: 0.42)
            .stroke(
                LinearGradient(
                    colors: [
                        highlightColor.opacity(0.65 * clamped),
                        highlightColor.opacity(0.10 * clamped),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                style: StrokeStyle(lineWidth: 1, lineCap: .round)
            )
            .padding(0.75)
            .allowsHitTesting(false)
    }
}

/// Crisp bottom +Z thickness contact bevel shared by elevated cards and drawers
/// across non-neumorphic material themes.
struct PurahBottomContactBevelOverlay<S: InsettableShape>: View {
    let shape: S
    let shadowColor: Color
    let lineWidth: CGFloat

    init(shape: S, shadowColor: Color, lineWidth: CGFloat = 1.0) {
        self.shape = shape
        self.shadowColor = shadowColor
        self.lineWidth = lineWidth
    }

    var body: some View {
        shape
            .strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: Color.clear, location: 0.0),
                        .init(color: Color.clear, location: 0.72),
                        .init(color: shadowColor, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: lineWidth
            )
            .allowsHitTesting(false)
    }
}

// MARK: - Zero-Clip Neumorphic Cushion (OP-1 / Braun Keycap Principle)

/// Renders 80% of neumorphic 3D volume *inside* the rounded perimeter via soft
/// 5.5pt–7pt inner pillow shoulders, a subtle domed center lift, and a crisp
/// 0.6pt diagonal perimeter seam. Placed inside `.clipShape(shape)` so zero
/// un-decayed blur ever leaks past tight container margins.
public struct PurahNeumorphicInnerPillowOverlay<S: InsettableShape>: View {
    public let shape: S
    public let isDark: Bool
    public let lightColor: Color
    public let darkColor: Color
    public let isPressed: Bool

    public init(
        shape: S,
        isDark: Bool,
        lightColor: Color,
        darkColor: Color,
        isPressed: Bool = false
    ) {
        self.shape = shape
        self.isDark = isDark
        self.lightColor = lightColor
        self.darkColor = darkColor
        self.isPressed = isPressed
    }

    public var body: some View {
        ZStack {
            if isPressed {
                // -Z pressed keycap dimple: top-leading soft dark inner crease (5pt)
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: [
                            .init(color: darkColor.opacity(isDark ? 0.72 : 0.48), location: 0.0),
                            .init(color: darkColor.opacity(isDark ? 0.22 : 0.14), location: 0.45),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 5.0)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            darkColor.opacity(isDark ? 0.58 : 0.38),
                            darkColor.opacity(isDark ? 0.16 : 0.10),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 5.0)
                    Spacer(minLength: 0)
                }

                // Bottom-trailing soft light inner bounce (4pt)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            lightColor.opacity(isDark ? 0.10 : 0.24),
                            lightColor.opacity(isDark ? 0.30 : 0.68)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 4.0)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            lightColor.opacity(isDark ? 0.08 : 0.18),
                            lightColor.opacity(isDark ? 0.24 : 0.55)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 4.0)
                }

                // Inverted crisp diagonal seam
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            darkColor.opacity(isDark ? 0.78 : 0.50),
                            Color.clear,
                            lightColor.opacity(isDark ? 0.38 : 0.72)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            } else {
                // +Z molded dome/pillow: soft top & leading light shoulders (7pt)
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: [
                            .init(color: lightColor.opacity(isDark ? 0.42 : 0.78), location: 0.0),
                            .init(color: lightColor.opacity(isDark ? 0.12 : 0.25), location: 0.45),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 7.0)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            lightColor.opacity(isDark ? 0.32 : 0.65),
                            lightColor.opacity(isDark ? 0.09 : 0.18),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 7.0)
                    Spacer(minLength: 0)
                }

                // Soft bottom & trailing roll-off shoulders (7pt)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            darkColor.opacity(isDark ? 0.16 : 0.10),
                            darkColor.opacity(isDark ? 0.55 : 0.36)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 7.0)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            darkColor.opacity(isDark ? 0.12 : 0.08),
                            darkColor.opacity(isDark ? 0.42 : 0.28)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 7.0)
                }

                // Subtle domed center lift (diagonal soft sheen)
                LinearGradient(
                    colors: [
                        lightColor.opacity(isDark ? 0.09 : 0.22),
                        Color.clear,
                        darkColor.opacity(isDark ? 0.08 : 0.06)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Crisp 0.6pt diagonal perimeter seam
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            lightColor.opacity(isDark ? 0.55 : 0.85),
                            Color.clear,
                            darkColor.opacity(isDark ? 0.65 : 0.45)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.6
                )
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

/// Renders the remaining 20% micro-seated outer relief using TWO INDEPENDENT
/// SIBLING `shape.fill(baseFill)` layers inside a `ZStack` (never chained
/// `.shadow().shadow()`). Total Gaussian footprint decays to alpha = 0 within
/// <= 5.9pt so compact 7–8pt scroll list margins never slice straight lines.
public struct PurahNeumorphicSeatedShadowBackground<S: Shape>: View {
    public let shape: S
    public let baseFill: Color
    public let isDark: Bool
    public let lightColor: Color
    public let darkColor: Color
    public let isHovered: Bool
    public let isPressed: Bool

    public init(
        shape: S,
        baseFill: Color,
        isDark: Bool,
        lightColor: Color,
        darkColor: Color,
        isHovered: Bool = false,
        isPressed: Bool = false
    ) {
        self.shape = shape
        self.baseFill = baseFill
        self.isDark = isDark
        self.lightColor = lightColor
        self.darkColor = darkColor
        self.isHovered = isHovered
        self.isPressed = isPressed
    }

    public var body: some View {
        ZStack {
            if isPressed {
                shape.fill(baseFill)
            } else {
                // Sibling 1: Top-left micro-seat halo (decays within <= 4.65pt at rest)
                shape
                    .fill(baseFill)
                    .shadow(
                        color: lightColor.opacity(isDark ? 0.26 : 0.58),
                        radius: isHovered ? 2.0 : 1.5,
                        x: -0.9,
                        y: -0.9
                    )

                // Sibling 2: Bottom-right micro-seat shadow (decays within <= 5.9pt at rest)
                shape
                    .fill(baseFill)
                    .shadow(
                        color: darkColor.opacity(isDark ? 0.55 : 0.36),
                        radius: isHovered ? 2.4 : 1.8,
                        x: 1.1,
                        y: 1.4
                    )
            }
        }
        .allowsHitTesting(false)
    }
}
