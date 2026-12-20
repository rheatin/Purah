// Sources/PurahUI/Common/PurahSettingsControls.swift
import SwiftUI
import PurahCore

// MARK: - Settings Card
/// The titled panel every settings tab is built from.
///
/// It used to exist as an identical private copy in three tabs, so a change to
/// the padding, the border or the background had to be made three times.
public struct PurahSettingsCard<Content: View>: View {
    public let title: String
    public let icon: String
    public let usesNeutralIcon: Bool
    @ViewBuilder public let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        icon: String,
        usesNeutralIcon: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.usesNeutralIcon = usesNeutralIcon
        self.content = content
    }

    public var body: some View {
        let spec = tokens.surfaceSpec
        let radius = CGFloat(tokens.geometry.cardRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .elevatedCard)
        let headerIconTint = usesNeutralIcon
            ? tokens.hudSecondaryInk
            : tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(headerIconTint)
                Text(title)
                    .font(tokens.displayFont(size: 13, weight: .semibold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .textCase(tokens.uppercaseSectionLabels ? .uppercase : nil)
                    .lineLimit(1)
            }

            content()
        }
        .padding(16)
        // Fill the column rather than sizing to content: a card that hugs its
        // widest row makes the cards beside it different widths.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                if reduceTransparency {
                    Rectangle().fill(tokens.surface1)
                } else {
                    Rectangle().fill(tokens.cardFill)
                    if !replacesAll {
                        PurahTopLightSheenOverlay(
                            strength: spec.topLightSheenStrength * 0.65,
                            isDark: tokens.isDark,
                            backdropMode: spec.backdropMode,
                            crispness: spec.sheenSpecularCrispness
                        )
                        PurahMaterialGrainOverlay(
                            texture: spec.texture,
                            themeId: tokens.themeId,
                            isDark: tokens.isDark,
                            intensityScale: 0.50
                        )
                    }
                }
                PurahSurfaceCustomChromeLayer(
                    tokens: tokens,
                    slot: .elevatedCard,
                    placement: .underlay,
                    cornerRadius: radius,
                    surfaceFillHex: tokens.variant.cardFillHex,
                    glowStrengthOverride: reduceTransparency ? 0.0 : nil
                )
            }
        )
        .clipShape(shape)
        .overlay(
            ZStack {
                if reduceTransparency {
                    shape.strokeBorder(
                        tokens.hairlineBorder,
                        lineWidth: CGFloat(tokens.geometry.borderWidth)
                    )
                } else {
                    if !replacesAll {
                        PurahInnerShadowStackOverlay(
                            shape: shape,
                            shadows: spec.cardInnerShadows,
                            tokens: tokens
                        )
                    }

                    PurahStrokeStackOverlay(
                        shape: shape,
                        strokes: spec.cardStrokes,
                        slot: .elevatedCard,
                        tokens: tokens
                    )
                }

                PurahSurfaceCustomChromeLayer(
                    tokens: tokens,
                    slot: .elevatedCard,
                    placement: .overlay,
                    cornerRadius: radius,
                    surfaceFillHex: tokens.variant.cardFillHex,
                    glowStrengthOverride: reduceTransparency ? 0.0 : nil
                )
                .clipShape(shape)
            }
            .allowsHitTesting(false)
        )
        .background {
            if !reduceTransparency && !spec.cardOuterShadows.isEmpty {
                PurahSeatedShadowStackBackground(
                    shape: shape,
                    baseFill: tokens.cardFill,
                    shadows: spec.cardOuterShadows,
                    tokens: tokens
                )
            }
        }
    }
}

// MARK: - Themed Segmented Capsule Picker
public struct PurahThemedSegmentedPicker<T: Hashable>: View {
    public let options: [T]
    public let titleForOption: (T) -> String
    public let iconForOption: ((T) -> String?)?
    @Binding public var selection: T
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredOption: T? = nil

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        options: [T],
        selection: Binding<T>,
        titleForOption: @escaping (T) -> String,
        iconForOption: ((T) -> String?)? = nil
    ) {
        self.options = options
        self._selection = selection
        self.titleForOption = titleForOption
        self.iconForOption = iconForOption
    }

    public var body: some View {
        let adaptedAccent = tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)
        let switchAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.tabSwitch, reduceMotion: reduceMotion)
        let hoverAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion)
        let pillShape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)

        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = (selection == option)
                let isHovered = (hoveredOption == option)
                Button {
                    withAnimation(switchAnimation) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let iconName = iconForOption?(option), !iconName.isEmpty {
                            Image(systemName: iconName)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                        }
                        Text(titleForOption(option))
                            .font(tokens.bodyFont(size: 11, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundColor(
                        isSelected
                            ? adaptedAccent
                            : (isHovered ? tokens.hudPrimaryInk.opacity(0.88) : tokens.hudSecondaryInk)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .background(
                        ZStack {
                            if isSelected {
                                pillShape
                                    .fill(tokens.controlElevatedFill)
                                    .shadow(
                                        color: tokens.elevatedBottomContactShadow.opacity(0.85),
                                        radius: 2,
                                        x: 0,
                                        y: 1
                                    )
                                    .overlay(
                                        ZStack {
                                            if tokens.elevatedSpecularStrength > 0.05 {
                                                pillShape
                                                    .strokeBorder(
                                                        LinearGradient(
                                                            colors: [tokens.elevatedTopCatchlight, Color.clear],
                                                            startPoint: .top,
                                                            endPoint: .bottom
                                                        ),
                                                        lineWidth: 0.85
                                                    )
                                                    .padding(0.35)
                                            }
                                            pillShape
                                                .strokeBorder(
                                                    tokens.isDark
                                                        ? tokens.primaryAccent.opacity(0.35)
                                                        : tokens.cardBorder,
                                                    lineWidth: 0.8
                                                )
                                        }
                                        .allowsHitTesting(false)
                                    )
                            } else if isHovered {
                                pillShape
                                    .fill(tokens.hudPrimaryInk.opacity(tokens.isDark ? 0.05 : 0.04))
                            }
                        }
                    )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(hoverAnimation) {
                        if hovering {
                            hoveredOption = option
                        } else if hoveredOption == option {
                            hoveredOption = nil
                        }
                    }
                }
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(tokens.controlFill)
        .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius) + 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius) + 2, style: .continuous)
                .strokeBorder(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }
}

// MARK: - Themed Menu Dropdown Picker
public struct PurahThemedMenuPicker<T: Hashable>: View {
    public let options: [T]
    public let titleForOption: (T) -> String
    @Binding public var selection: T
    public let fillsAvailableWidth: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        options: [T],
        selection: Binding<T>,
        titleForOption: @escaping (T) -> String,
        fillsAvailableWidth: Bool = false
    ) {
        self.options = options
        self._selection = selection
        self.titleForOption = titleForOption
        self.fillsAvailableWidth = fillsAvailableWidth
    }

    public var body: some View {
        let controlShape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
        let commitAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.confirm, reduceMotion: reduceMotion)
        let hoverAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion)

        PurahDropdown(
            entries: options.map { option in
                .item(PurahDropdownItem(
                    id: String(describing: option),
                    title: titleForOption(option),
                    isSelected: selection == option,
                    action: {
                        withAnimation(commitAnimation) {
                            selection = option
                        }
                    }
                ))
            },
            presentation: .popover(),
            panelWidth: 200
        ) {
            HStack(spacing: 5) {
                Text(titleForOption(selection))
                    .font(tokens.bodyFont(size: 11, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if fillsAvailableWidth {
                    Spacer(minLength: 4)
                }

                // Small and quiet: at full size the arrow's ink sat to the
                // right of the value and pulled the whole field off centre,
                // even when the two were measured as centred together.
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(isHovered ? 0.95 : 0.7))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: fillsAvailableWidth ? .infinity : nil, alignment: .leading)
            .background(isHovered ? tokens.controlElevatedFill : tokens.controlFill)
            .clipShape(controlShape)
            .overlay(
                controlShape.strokeBorder(
                    isHovered ? tokens.hudSecondaryInk.opacity(0.38) : tokens.cardBorder,
                    lineWidth: tokens.geometry.borderWidth
                )
            )
            .onHover { hovering in
                withAnimation(hoverAnimation) {
                    isHovered = hovering
                }
            }
        }
        .help(titleForOption(selection))
    }
}

// MARK: - Themed Slider Row with Monospaced Value Badge
public struct PurahThemedSliderRow: View {
    public let title: String
    public var subtitle: String?
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public var step: Double?
    public let valueBadgeText: String
    public var onEditingChanged: ((Double) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double? = nil,
        valueBadgeText: String,
        onEditingChanged: ((Double) -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self._value = value
        self.range = range
        self.step = step
        self.valueBadgeText = valueBadgeText
        self.onEditingChanged = onEditingChanged
    }

    public var body: some View {
        let badgeAccent = tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)
        let badgeShape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(tokens.bodyFont(size: 11.5, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)

                    if let sub = subtitle {
                        Text(sub)
                            .font(tokens.bodyFont(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                }

                Spacer()

                Text(valueBadgeText)
                    .font(tokens.monoFont(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(badgeAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(badgeShape.fill(tokens.primaryAccent.opacity(tokens.isDark ? 0.14 : 0.11)))
                    .overlay(
                        badgeShape.strokeBorder(
                            badgeAccent.opacity(0.22),
                            lineWidth: 0.65
                        )
                    )
            }

            let sliderBinding = Binding(
                get: { value },
                set: {
                    value = $0
                    onEditingChanged?($0)
                }
            )
            // The heading is drawn as a sibling `Text`, so without this the
            // slider announces only its percentage, with no subject or unit.
            Group {
                if let step {
                    Slider(value: sliderBinding, in: range, step: step)
                        .purahRowAccessibility(title, detail: subtitle)
                        .accessibilityValue(valueBadgeText)
                } else {
                    Slider(value: sliderBinding, in: range)
                        .purahRowAccessibility(title, detail: subtitle)
                        .accessibilityValue(valueBadgeText)
                }
            }
            .tint(tokens.primaryAccent)
        }
    }
}

// MARK: - Standardized Setting Toggle Row
/// Theme-native checkbox used where a switch would be too heavy.
///
/// macOS draws `ToggleStyle.checkbox` with the system accent, which ignores
/// Purah's theme accent entirely. This style keeps the checkbox shape but
/// resolves every colour and font through `PurahSurfaceTokens`.
public struct PurahCheckboxToggleStyle: ToggleStyle {
    public var helpText: String

    public init(helpText: String) {
        self.helpText = helpText
    }

    public func makeBody(configuration: Configuration) -> some View {
        PurahCheckboxToggleBody(configuration: configuration, helpText: helpText)
    }
}

private struct PurahCheckboxToggleBody: View {
    let configuration: ToggleStyle.Configuration
    let helpText: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    var body: some View {
        let shape = RoundedRectangle(
            // Track the theme's control radius instead of pinning 4pt: on
            // Tactile Studio (8pt controls) a 4pt checkbox read as a different
            // control family. Capped at 6 so a 14pt box never becomes a circle.
            cornerRadius: min(CGFloat(tokens.geometry.controlRadius), 6),
            style: .continuous
        )
        let ink = tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)
        let effectiveHovered = isEnabled && isHovered
        let toggleAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.micro, reduceMotion: reduceMotion)
        let hoverAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion)
        let uncheckedBorder = effectiveHovered
            ? tokens.hudSecondaryInk.opacity(0.75)
            : tokens.hudSecondaryInk.opacity(tokens.isDark ? 0.44 : 0.48)

        Button {
            withAnimation(toggleAnimation) {
                configuration.isOn.toggle()
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        } label: {
            HStack(spacing: 7) {
                shape
                    .fill(configuration.isOn
                          ? tokens.primaryAccent.opacity(tokens.isDark ? 0.26 : 0.16)
                          : (effectiveHovered ? tokens.controlElevatedFill : tokens.controlFill))
                    .frame(width: 14, height: 14)
                    .overlay(
                        shape.strokeBorder(
                            configuration.isOn
                                ? ink.opacity(0.92)
                                : uncheckedBorder,
                            lineWidth: max(0.8, tokens.geometry.borderWidth)
                        )
                    )
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(ink)
                        }
                    }

                configuration.label
                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(
                        configuration.isOn || effectiveHovered
                            ? tokens.hudPrimaryInk.opacity(0.92)
                            : tokens.hudSecondaryInk
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.tactile)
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
        .help(helpText)
        .accessibilityAddTraits(configuration.isOn ? [.isSelected] : [])
    }
}

public struct PurahSettingToggleRow: View {
    public let title: String
    public var subtitle: String?
    @Binding public var isOn: Bool

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(tokens.bodyFont(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .tint(tokens.primaryAccent)
                .purahRowAccessibility(title, detail: subtitle)
                .help(subtitle ?? title)
        }
    }
}

// MARK: - Standardized Setting Pill Picker Row
public struct PurahSettingPillPickerRow<T: Hashable>: View {
    public let title: String
    public var subtitle: String?
    public var badgeText: String?
    public let options: [T]
    @Binding public var selection: T
    public let titleForOption: (T) -> String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredOption: T? = nil
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        options: [T],
        selection: Binding<T>,
        titleForOption: @escaping (T) -> String
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badgeText = badgeText
        self.options = options
        self._selection = selection
        self.titleForOption = titleForOption
    }

    public var body: some View {
        let adaptedAccent = tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)
        let selectAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.micro, reduceMotion: reduceMotion)
        let hoverAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion)
        let pillShape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(tokens.bodyFont(size: 11.5, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(tokens.bodyFont(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                }

                Spacer()

                if let badge = badgeText, !badge.isEmpty {
                    Text(badge)
                        .font(tokens.monoFont(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(adaptedAccent)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(options, id: \.self) { opt in
                        let isSelected = (selection == opt)
                        let isHovered = (hoveredOption == opt)
                        Button {
                            withAnimation(selectAnimation) {
                                selection = opt
                            }
                        } label: {
                            Text(titleForOption(opt))
                                .font(tokens.bodyFont(size: 10, weight: isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? adaptedAccent : tokens.hudPrimaryInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    pillShape.fill(
                                        isSelected
                                            ? tokens.primaryAccent.opacity(tokens.isDark ? 0.16 : 0.12)
                                            : (isHovered ? tokens.controlElevatedFill : tokens.controlFill)
                                    )
                                )
                                .overlay(
                                    pillShape.strokeBorder(
                                        isSelected
                                            ? adaptedAccent.opacity(0.85)
                                            : (isHovered ? tokens.hudSecondaryInk.opacity(0.38) : tokens.cardBorder),
                                        lineWidth: isSelected ? 1.2 : tokens.geometry.borderWidth
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            withAnimation(hoverAnimation) {
                                if hovering {
                                    hoveredOption = opt
                                } else if hoveredOption == opt {
                                    hoveredOption = nil
                                }
                            }
                        }
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

// MARK: - Standardized Setting Stepper Row
public struct PurahSettingStepperRow: View {
    public let title: String
    public var subtitle: String?
    public var badgeText: String?
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public let step: Double

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1.0
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badgeText = badgeText
        self._value = value
        self.range = range
        self.step = step
    }

    public var body: some View {
        let adaptedAccent = tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)
        let spokenValue = (badgeText?.isEmpty == false) ? badgeText! : String(format: "%g", value)

        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(tokens.bodyFont(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if let badge = badgeText, !badge.isEmpty {
                    Text(badge)
                        .font(tokens.monoFont(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(adaptedAccent)
                }

                Stepper("", value: $value, in: range, step: step)
                    .labelsHidden()
                    .controlSize(.small)
                    .purahRowAccessibility(title, detail: subtitle)
                    .accessibilityValue(spokenValue)
                    .help(subtitle ?? title)
            }
        }
    }
}

// MARK: - Standardized Setting Action Row
public struct PurahSettingActionRow: View {
    public let title: String
    public var subtitle: String?
    public let buttonTitle: String
    public var systemIcon: String?
    public var role: String?
    public let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        systemIcon: String? = nil,
        role: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.buttonTitle = buttonTitle
        self.systemIcon = systemIcon
        self.role = role
        self.action = action
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(tokens.bodyFont(size: 11.5, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(tokens.bodyFont(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
            }

            Spacer(minLength: 8)

            Button(action: action) {
                HStack(spacing: 4) {
                    if let icon = systemIcon, !icon.isEmpty {
                        Image(systemName: icon)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    Text(buttonTitle)
                        .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundColor(buttonFgColor)
            }
            .buttonStyle(TactileKeycapButtonStyle(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                fillColor: buttonBgColor,
                borderColor: buttonBorderColor
            ))
            .accessibilityLabel(PurahA11y.rowLabel(buttonTitle, detail: title))
            .help(subtitle ?? buttonTitle)
        }
    }

    private var buttonBgColor: Color {
        if role == "destructive" {
            return tokens.dangerAccent.opacity(tokens.isDark ? 0.16 : 0.12)
        } else if role == "accent" {
            return tokens.primaryAccent.opacity(tokens.isDark ? 0.16 : 0.12)
        }
        return tokens.hudPrimaryInk.opacity(0.06)
    }

    private var buttonFgColor: Color {
        if role == "destructive" {
            return tokens.dangerAccent.adaptiveInk(for: tokens.colorScheme)
        } else if role == "accent" {
            return tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)
        }
        return tokens.hudPrimaryInk
    }

    private var buttonBorderColor: Color {
        if role == "destructive" {
            return tokens.dangerAccent.adaptiveInk(for: tokens.colorScheme).opacity(0.42)
        } else if role == "accent" {
            return tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme).opacity(0.42)
        }
        return tokens.cardBorder
    }

}

// MARK: - Standardized Setting Info Row
public struct PurahSettingInfoRow: View {
    public let title: String
    public var subtitle: String?
    public let valueText: String
    public var systemIcon: String?

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        valueText: String,
        systemIcon: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.valueText = valueText
        self.systemIcon = systemIcon
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let icon = systemIcon, !icon.isEmpty {
                        Image(systemName: icon)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    Text(title)
                        .font(tokens.bodyFont(size: 11.5, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(tokens.bodyFont(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
            }

            Spacer(minLength: 8)

            Text(valueText)
                .font(tokens.monoFont(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(tokens.hudSecondaryInk)
        }
    }
}
