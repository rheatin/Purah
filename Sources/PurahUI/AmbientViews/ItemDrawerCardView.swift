// Sources/PurahUI/AmbientViews/ItemDrawerCardView.swift
import SwiftUI
import AppKit
import PurahCore

// MARK: - Shared Drawer Primitives & Modifiers

public struct OptionalGlow: ViewModifier {
    public let color: Color
    public let enabled: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(color: Color, enabled: Bool) {
        self.color = color
        self.enabled = enabled
    }

    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let strength = CGFloat(tokens.glowStrength / 0.30)
        if enabled && tokens.glowEnabled && !reduceTransparency {
            if colorScheme == .dark {
                content
                    .shadow(color: color.opacity(0.8), radius: 3 * strength)
                    .shadow(color: color.opacity(0.4), radius: 6 * strength)
            } else {
                content
                    .shadow(color: color.adaptiveInk(for: .light).opacity(0.22), radius: 2.5 * strength)
            }
        } else {
            content
        }
    }
}
