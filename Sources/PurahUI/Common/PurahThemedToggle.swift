// Sources/PurahUI/Common/PurahThemedToggle.swift
import SwiftUI
import PurahCore

/// Compact, tactile pill switch routed strictly through `PurahSurfaceTokens`
/// and `PurahMotionPolicy` so it adapts natively to every Purah theme pack.
public struct PurahThemedToggle: View {
    @Binding public var isOn: Bool
    public var accentColor: Color?
    public var accessibilityLabel: String
    public var helpText: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        isOn: Binding<Bool>,
        accentColor: Color? = nil,
        accessibilityLabel: String,
        helpText: String? = nil
    ) {
        self._isOn = isOn
        self.accentColor = accentColor
        self.accessibilityLabel = accessibilityLabel
        self.helpText = helpText
    }

    public var body: some View {
        let activeAccent = accentColor ?? tokens.primaryAccent
        let trackShape = Capsule(style: .continuous)
        let toggleAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.press, reduceMotion: reduceMotion)
        let hoverAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion)

        Button {
            withAnimation(toggleAnimation) {
                isOn.toggle()
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        } label: {
            ZStack {
                trackShape
                    .fill(isOn ? activeAccent : tokens.recessedWellFill)
                    .overlay(
                        trackShape.strokeBorder(
                            isOn ? tokens.innerSpecularBorder : tokens.cardBorder,
                            lineWidth: isOn ? 0.75 : max(0.75, CGFloat(tokens.geometry.borderWidth))
                        )
                    )

                Circle()
                    .fill(isOn ? activeAccent.contrastingSolidInk : tokens.controlElevatedFill)
                    .frame(width: 13, height: 13)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isOn
                                    ? Color.clear
                                    : tokens.cardBorder.opacity(0.9),
                                lineWidth: 0.6
                            )
                    )
                    .shadow(
                        color: isOn ? tokens.contactShadow : tokens.elevatedBottomContactShadow,
                        radius: 1.5,
                        x: 0,
                        y: 0.75
                    )
                    .offset(x: isOn ? 6.5 : -6.5)
            }
            .frame(width: 30, height: 17)
            .brightness(isHovered ? (tokens.isDark ? 0.04 : -0.02) : 0)
            .contentShape(trackShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(hoverAnimation) {
                isHovered = hovering
            }
        }
        .animation(toggleAnimation, value: isOn)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .help(helpText ?? accessibilityLabel)
    }
}
