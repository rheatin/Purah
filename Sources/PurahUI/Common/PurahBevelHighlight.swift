import SwiftUI

struct RoundedBevelHighlight: View {
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .trim(from: 0, to: 0.35)
            .stroke(
                LinearGradient(
                    colors: [Color.white.opacity(0.58), Color.white.opacity(0.06), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                style: StrokeStyle(lineWidth: 1, lineCap: .round)
            )
            .padding(0.75)
            .allowsHitTesting(false)
    }
}
