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
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    @MainActor
    internal static func localizedStateValue(isOn: Bool) -> String {
        let key = isOn ? "common.on" : "common.off"
        let fallback = isOn ? "On" : "Off"
        let resolved = LocalizationManager.shared.localized(key)
        return resolved == key ? fallback : resolved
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
        let effectiveHovered = isEnabled && isHovered

        Button {
            withAnimation(toggleAnimation) {
                isOn.toggle()
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        } label: {
            EmptyView()
        }
        .buttonStyle(
            PurahTogglePressStyle(
                isOn: isOn,
                isEnabled: isEnabled,
                isHovered: effectiveHovered,
                reduceMotion: reduceMotion,
                activeAccent: activeAccent,
                tokens: tokens,
                trackShape: trackShape
            )
        )
        .opacity(isEnabled ? 1.0 : 0.45)
        .onHover { hovering in
            guard isEnabled else {
                isHovered = false
                return
            }
            withAnimation(hoverAnimation) {
                isHovered = hovering
            }
        }
        .animation(toggleAnimation, value: isOn)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(Self.localizedStateValue(isOn: isOn))
        .accessibilityAddTraits(.isButton)
        .help(helpText ?? accessibilityLabel)
    }
}

private struct PurahTogglePressStyle: ButtonStyle {
    let isOn: Bool
    let isEnabled: Bool
    let isHovered: Bool
    let reduceMotion: Bool
    let activeAccent: Color
    let tokens: PurahSurfaceTokens
    let trackShape: Capsule

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = isEnabled && configuration.isPressed
        let stretchesThumb = isPressed && !reduceMotion
        let thumbWidth: CGFloat = stretchesThumb ? 15.5 : 13.0
        let thumbOffset: CGFloat = isOn
            ? (stretchesThumb ? 5.25 : 6.5)
            : (stretchesThumb ? -5.25 : -6.5)
        let offBorderOpacity: Double = isHovered ? 1.0 : 0.85

        ZStack {
            trackShape
                .fill(isOn ? activeAccent : tokens.recessedWellFill)
                .overlay(
                    trackShape.strokeBorder(
                        isOn
                            ? tokens.innerSpecularBorder
                            : tokens.cardBorder.opacity(offBorderOpacity),
                        lineWidth: isOn ? 0.75 : max(0.75, CGFloat(tokens.geometry.borderWidth))
                    )
                )

            Capsule(style: .continuous)
                .fill(isOn ? activeAccent.contrastingSolidInk : tokens.controlElevatedFill)
                .frame(width: thumbWidth, height: 13)
                .overlay(
                    Capsule(style: .continuous)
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
                .offset(x: thumbOffset)
        }
        .frame(width: 30, height: 17)
        .brightness(isPressed ? -0.02 : (isHovered ? (tokens.isDark ? 0.04 : -0.02) : 0))
        .contentShape(trackShape)
        .animation(
            PurahMotionPolicy.animation(PurahMotionPolicy.press, reduceMotion: reduceMotion),
            value: isPressed
        )
    }
}
