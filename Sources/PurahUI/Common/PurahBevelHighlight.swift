// Sources/PurahUI/Common/PurahBevelHighlight.swift
import SwiftUI

/// Subtle top-leading arc specular catchlight for rounded surfaces.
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

/// Crisp bottom +Z thickness contact bevel helper usable on any `InsettableShape`.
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
