// Sources/PurahUI/Plugins/PurahDeclarativeViewRenderer.swift
import SwiftUI
import AppKit
import PurahCore

/// Renders a typed `PurahDeclarativeNode` tree into theme-adapted native
/// SwiftUI views using Purah's real parametric material modifiers
/// (`.liquidCardBackground()`, `TactileKeycapButtonStyle`, `.purahRecessedWell()`)
/// and live `PurahSurfaceTokens` from `ThemeManager.shared`.
@MainActor
public struct PurahDeclarativeViewRenderer: View {
    public let node: PurahDeclarativeNode?
    public let runtimeState: PurahJSPluginRuntimeState
    /// Optional accent override (e.g. user-selected custom pod color or live telemetry tint).
    /// When `nil`, the renderer resolves `tokens.primaryAccent` live on every theme switch.
    public let accentColor: Color?
    public let pluginDirectoryURL: URL?
    public let allowedURLSchemes: [String]
    public let onAction: (String) -> Void
    public let onValueAction: ((String, String) -> Void)?
    public let onOpenURL: ((URL) -> Void)?
    public let onRetry: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    public init(
        node: PurahDeclarativeNode?,
        runtimeState: PurahJSPluginRuntimeState = .ready,
        accentColor: Color? = nil,
        pluginDirectoryURL: URL? = nil,
        allowedURLSchemes: [String] = [],
        onAction: @escaping (String) -> Void = { _ in },
        onValueAction: ((String, String) -> Void)? = nil,
        onOpenURL: ((URL) -> Void)? = nil,
        onRetry: (() -> Void)? = nil
    ) {
        self.node = node
        self.runtimeState = runtimeState
        self.accentColor = accentColor
        self.pluginDirectoryURL = pluginDirectoryURL
        self.allowedURLSchemes = allowedURLSchemes
        self.onAction = onAction
        self.onValueAction = onValueAction
        self.onOpenURL = onOpenURL
        self.onRetry = onRetry
    }

    private var tokens: PurahSurfaceTokens {
        _ = ThemeManager.shared.activeThemePackId
        _ = ThemeManager.shared.forceMonochromePods
        return ThemeManager.shared.surfaceTokens(for: colorScheme)
    }

    public var body: some View {
        let currentTokens = tokens
        let liveAccent: Color = (ThemeManager.shared.forceMonochromePods ? nil : accentColor)
            ?? currentTokens.primaryAccent

        switch runtimeState {
        case .error(let message):
            errorStateCard(message: message, tokens: currentTokens)
        case .ready:
            if let node {
                PurahDeclarativeNodeView(
                    node: node,
                    accentColor: liveAccent,
                    pluginDirectoryURL: pluginDirectoryURL,
                    allowedURLSchemes: allowedURLSchemes,
                    onAction: onAction,
                    onValueAction: onValueAction ?? { id, _ in onAction(id) },
                    onOpenURL: onOpenURL
                )
            } else {
                emptyStateCard(tokens: currentTokens)
            }
        }
    }

    private func errorStateCard(message: String, tokens: PurahSurfaceTokens) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(tokens.dangerAccent.adaptiveInk(for: colorScheme))
                Text("Plugin Runtime Error")
                    .font(tokens.displayFont(size: 12, weight: .semibold))
                    .foregroundColor(tokens.hudPrimaryInk)
                Spacer(minLength: 4)
            }

            Text(message)
                .font(tokens.monoFont(size: 10.5, weight: .regular))
                .foregroundColor(tokens.hudSecondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            if let onRetry {
                Button {
                    onRetry()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Retry")
                            .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                .buttonStyle(TactileKeycapButtonStyle())
                .help("Retry rendering plugin")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidCardBackground(strokeColor: tokens.dangerAccent.opacity(0.65))
    }

    private func emptyStateCard(tokens: PurahSurfaceTokens) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "square.dashed")
                .font(.system(size: 11))
                .foregroundColor(tokens.hudSecondaryInk)
            Text("No content")
                .font(tokens.bodyFont(size: 11, weight: .regular))
                .foregroundColor(tokens.hudSecondaryInk)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidCardBackground()
    }
}

@MainActor
private struct PurahDeclarativeNodeView: View {
    let node: PurahDeclarativeNode
    let accentColor: Color
    let pluginDirectoryURL: URL?
    let allowedURLSchemes: [String]
    let onAction: (String) -> Void
    let onValueAction: (String, String) -> Void
    let onOpenURL: ((URL) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        _ = ThemeManager.shared.activeThemePackId
        _ = ThemeManager.shared.forceMonochromePods
        return ThemeManager.shared.surfaceTokens(for: colorScheme)
    }

    private func childView(for child: PurahDeclarativeNode) -> PurahDeclarativeNodeView {
        PurahDeclarativeNodeView(
            node: child,
            accentColor: accentColor,
            pluginDirectoryURL: pluginDirectoryURL,
            allowedURLSchemes: allowedURLSchemes,
            onAction: onAction,
            onValueAction: onValueAction,
            onOpenURL: onOpenURL
        )
    }

    var body: some View {
        switch node {
        case .vstack(let spacing, let alignment, let children):
            VStack(alignment: resolveHorizontalAlignment(alignment), spacing: CGFloat(spacing ?? 8)) {
                ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                    childView(for: child)
                }
            }

        case .hstack(let spacing, let alignment, let children):
            HStack(alignment: resolveVerticalAlignment(alignment), spacing: CGFloat(spacing ?? 8)) {
                ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                    childView(for: child)
                }
            }

        case .card(let title, let subtitle, let children):
            renderCard(title: title, subtitle: subtitle, children: children)

        case .text(let text, let style, let tone, let colorHex, let lineLimit):
            renderText(text: text, style: style ?? .body, tone: tone, colorHex: colorHex, lineLimit: lineLimit)

        case .badge(let text, let tone, let colorHex):
            renderBadge(text: text, tone: tone, colorHex: colorHex)

        case .metricRing(let value, let unit, let subtitle, let progress, let rightTitle, let rightSubtitle, let tone, let colorHex):
            renderMetricRing(
                value: value,
                unit: unit,
                subtitle: subtitle,
                progress: progress,
                rightTitle: rightTitle,
                rightSubtitle: rightSubtitle,
                tone: tone,
                colorHex: colorHex
            )

        case .barChart(let bars, let height):
            renderBarChart(bars: bars, height: height)

        case .progressRow(let title, let subtitle, let trailing, let progress, let tone, let colorHex, let actionId):
            renderProgressRow(
                title: title,
                subtitle: subtitle,
                trailing: trailing,
                progress: progress,
                tone: tone,
                colorHex: colorHex,
                actionId: actionId
            )

        case .button(let id, let title, let systemIcon, let subtitle, let style, let tone, let colorHex, let help):
            renderButton(
                id: id,
                title: title,
                systemIcon: systemIcon,
                subtitle: subtitle,
                style: style ?? .standard,
                tone: tone,
                colorHex: colorHex,
                help: help,
                fillWidth: true
            )

        case .buttonRow(let items):
            HStack(spacing: 6) {
                ForEach(items) { item in
                    renderButton(
                        id: item.id,
                        title: item.title,
                        systemIcon: item.systemIcon,
                        subtitle: item.subtitle,
                        style: item.style ?? .standard,
                        tone: item.tone,
                        colorHex: item.colorHex,
                        help: item.help,
                        fillWidth: true
                    )
                }
            }

        case .textField(let id, let value, let placeholder, let label, let submitActionId):
            PurahDeclarativeTextFieldView(
                id: id,
                value: value,
                placeholder: placeholder,
                label: label,
                submitActionId: submitActionId,
                accentColor: accentColor,
                onValueAction: onValueAction
            )

        case .toggle(let id, let title, let subtitle, let isOn, let tone, let colorHex):
            renderToggle(
                id: id,
                title: title,
                subtitle: subtitle,
                isOn: isOn,
                tone: tone,
                colorHex: colorHex
            )

        case .slider(let id, let title, let value, let minVal, let maxVal, let step, let trailing, let tone, let colorHex):
            renderRangeControl(
                id: id,
                title: title,
                value: value,
                minVal: minVal,
                maxVal: maxVal,
                step: step,
                trailing: trailing,
                tone: tone,
                colorHex: colorHex
            )

        case .picker(let id, let title, let selectedId, let options, let help):
            renderPicker(
                id: id,
                title: title,
                selectedId: selectedId,
                options: options,
                help: help
            )

        case .image(let systemIcon, let assetPath, let width, let height, let tone, let colorHex, let accessibilityLabel):
            renderImage(
                systemIcon: systemIcon,
                assetPath: assetPath,
                width: width,
                height: height,
                tone: tone,
                colorHex: colorHex,
                accessibilityLabel: accessibilityLabel
            )

        case .markdown(let text, let tone, let colorHex, let lineLimit):
            renderMarkdown(text: text, tone: tone, colorHex: colorHex, lineLimit: lineLimit)

        case .link(let title, let url, let systemIcon, let tone, let colorHex, let help):
            renderLink(
                title: title,
                url: url,
                systemIcon: systemIcon,
                tone: tone,
                colorHex: colorHex,
                help: help
            )

        case .divider:
            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: max(0.5, CGFloat(tokens.geometry.borderWidth)))

        case .spacer(let minLength):
            Spacer(minLength: minLength.map { CGFloat($0) })
        }
    }

    // MARK: - Sub-Renderers

    private func renderCard(title: String?, subtitle: String?, children: [PurahDeclarativeNode]) -> some View {
        let currentTokens = tokens
        return VStack(alignment: .leading, spacing: 7) {
            if title != nil || subtitle != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let title, !title.isEmpty {
                        Text(currentTokens.uppercaseSectionLabels ? title.uppercased() : title)
                            .font(currentTokens.displayFont(size: 11, weight: .semibold))
                            .tracking(currentTokens.labelTracking)
                            .foregroundColor(currentTokens.hudPrimaryInk)
                            .lineLimit(1)
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(currentTokens.bodyFont(size: 9.5, weight: .regular))
                            .foregroundColor(currentTokens.hudSecondaryInk)
                            .lineLimit(1)
                    }
                }
            }

            ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                childView(for: child)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidCardBackground(strokeColor: accentColor.opacity(0.45))
    }

    private func renderText(
        text: String,
        style: PurahDeclarativeNode.TextStyle,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?,
        lineLimit: Int?
    ) -> some View {
        let currentTokens = tokens
        let resolvedFont: Font
        let defaultColor: Color
        let tracking: CGFloat

        switch style {
        case .title:
            resolvedFont = currentTokens.displayFont(size: 14, weight: .bold)
            defaultColor = currentTokens.hudPrimaryInk
            tracking = currentTokens.titleTracking
        case .headline:
            resolvedFont = currentTokens.displayFont(size: 12, weight: .semibold)
            defaultColor = currentTokens.hudPrimaryInk
            tracking = currentTokens.labelTracking
        case .body:
            resolvedFont = currentTokens.bodyFont(size: 11, weight: .regular)
            defaultColor = currentTokens.hudPrimaryInk
            tracking = 0
        case .caption:
            resolvedFont = currentTokens.bodyFont(size: 9.5, weight: .medium)
            defaultColor = currentTokens.hudSecondaryInk
            tracking = 0
        case .mono:
            resolvedFont = currentTokens.monoFont(size: 10.5, weight: .medium)
            defaultColor = currentTokens.hudPrimaryInk
            tracking = 0
        case .metric:
            resolvedFont = currentTokens.monoFont(size: 18, weight: .bold)
            defaultColor = currentTokens.hudPrimaryInk
            tracking = 0
        }

        let ink: Color
        if tone != nil || (colorHex != nil && !(colorHex?.isEmpty ?? true)) {
            ink = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens).adaptiveInk(for: colorScheme)
        } else {
            ink = defaultColor
        }

        return Text(text)
            .font(resolvedFont)
            .tracking(tracking)
            .foregroundColor(ink)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: lineLimit == nil)
    }

    private func renderBadge(text: String, tone: PurahDeclarativeNode.Tone?, colorHex: String?) -> some View {
        let currentTokens = tokens
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        let ink = tint.adaptiveInk(for: colorScheme)
        return Text(currentTokens.uppercaseSectionLabels ? text.uppercased() : text)
            .font(currentTokens.monoFont(size: 9.5, weight: .semibold))
            .tracking(currentTokens.labelTracking * 0.5)
            .foregroundColor(ink)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(tint.opacity(currentTokens.isDark ? 0.18 : 0.12))
            )
            .overlay(
                Capsule()
                    .strokeBorder(tint.opacity(currentTokens.isDark ? 0.38 : 0.30), lineWidth: max(0.6, CGFloat(currentTokens.geometry.borderWidth) * 0.75))
            )
    }

    private func renderMetricRing(
        value: String,
        unit: String?,
        subtitle: String?,
        progress: Double,
        rightTitle: String?,
        rightSubtitle: String?,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?
    ) -> some View {
        let currentTokens = tokens
        let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        let inkTint = tint.adaptiveInk(for: colorScheme)
        let ringStroke = AngularGradient(
            gradient: Gradient(colors: [tint.harmonicSecondary(), tint]),
            center: .center,
            startAngle: .degrees(0),
            endAngle: .degrees(max(12, 360 * clamped))
        )

        return HStack(spacing: 11) {
            ZStack {
                Circle()
                    .stroke(currentTokens.recessedWellFill, lineWidth: 5)
                Circle()
                    .strokeBorder(currentTokens.hairlineBorder.opacity(0.65), lineWidth: 0.6)
                    .padding(2.5)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(ringStroke, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(
                        color: currentTokens.glowEnabled
                            ? tint.opacity(0.45 * currentTokens.glowStrength)
                            : Color.clear,
                        radius: currentTokens.glowEnabled ? 3.5 : 0
                    )
                VStack(spacing: 0) {
                    Text(value)
                        .font(currentTokens.monoFont(size: 12, weight: .bold))
                        .monospacedDigit()
                        .foregroundColor(currentTokens.hudPrimaryInk)
                        .lineLimit(1)
                    if let unit, !unit.isEmpty {
                        Text(unit)
                            .font(currentTokens.bodyFont(size: 8, weight: .semibold))
                            .foregroundColor(currentTokens.hudSecondaryInk)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 2) {
                if let rightTitle, !rightTitle.isEmpty {
                    Text(rightTitle)
                        .font(currentTokens.displayFont(size: 12, weight: .semibold))
                        .tracking(currentTokens.labelTracking * 0.5)
                        .foregroundColor(currentTokens.hudPrimaryInk)
                        .lineLimit(1)
                }
                if let rightSubtitle, !rightSubtitle.isEmpty {
                    Text(rightSubtitle)
                        .font(currentTokens.monoFont(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(currentTokens.hudSecondaryInk)
                        .lineLimit(1)
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(currentTokens.bodyFont(size: 9.5, weight: .medium))
                        .foregroundColor(inkTint.opacity(0.88))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func renderBarChart(bars: [PurahDeclarativeNode.BarItem], height: Double?) -> some View {
        let currentTokens = tokens
        let chartHeight = max(24, CGFloat(height ?? 36))
        let wellRadius = CGFloat(currentTokens.geometry.controlRadius)
        let barCorner = max(2, min(CGFloat(currentTokens.geometry.controlRadius) * 0.45, 3.5))

        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(bars) { bar in
                let clamped = min(max(bar.ratio.isFinite ? bar.ratio : 0, 0), 1)
                let fillTint = resolvedTint(tone: bar.tone, colorHex: bar.colorHex, tokens: currentTokens)
                let barGradient = LinearGradient(
                    colors: bar.isHighlighted
                        ? [fillTint.opacity(0.96), fillTint.opacity(0.72)]
                        : [fillTint.opacity(currentTokens.isDark ? 0.52 : 0.48), fillTint.opacity(currentTokens.isDark ? 0.28 : 0.24)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(spacing: 4) {
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: barCorner, style: .continuous)
                            .fill(currentTokens.hudPrimaryInk.opacity(currentTokens.isDark ? 0.05 : 0.045))
                            .frame(height: chartHeight)
                        RoundedRectangle(cornerRadius: barCorner, style: .continuous)
                            .fill(barGradient)
                            .overlay(alignment: .top) {
                                if clamped > 0.04 {
                                    RoundedRectangle(cornerRadius: barCorner, style: .continuous)
                                        .fill(currentTokens.innerSpecularBorder.opacity(bar.isHighlighted ? 0.55 : 0.22))
                                        .frame(height: 1)
                                }
                            }
                            .frame(height: max(clamped > 0 ? 3 : 0, chartHeight * clamped))
                            .shadow(
                                color: (bar.isHighlighted && currentTokens.glowEnabled)
                                    ? fillTint.opacity(0.42 * currentTokens.glowStrength)
                                    : Color.clear,
                                radius: currentTokens.glowEnabled ? 3 : 0
                            )
                    }
                    Text(bar.label)
                        .font(currentTokens.monoFont(size: 8.5, weight: bar.isHighlighted ? .bold : .medium))
                        .foregroundColor(bar.isHighlighted ? currentTokens.hudPrimaryInk : currentTokens.hudSecondaryInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .purahRecessedWell(cornerRadius: wellRadius, accentColor: accentColor)
    }

    private func renderProgressRow(
        title: String,
        subtitle: String?,
        trailing: String?,
        progress: Double,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?,
        actionId: String?
    ) -> some View {
        let currentTokens = tokens
        let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        let isInteractive = actionId != nil && !(actionId?.isEmpty ?? true)
        let rowContent = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(currentTokens.bodyFont(size: 11, weight: .semibold))
                        .foregroundColor(currentTokens.hudPrimaryInk)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(currentTokens.bodyFont(size: 9.5, weight: .regular))
                            .foregroundColor(currentTokens.hudSecondaryInk)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let trailing, !trailing.isEmpty {
                    Text(trailing)
                        .font(currentTokens.monoFont(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(tint.adaptiveInk(for: colorScheme))
                        .lineLimit(1)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.clear
                    if clamped > 0 {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.95), tint.harmonicSecondary().opacity(0.85)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(4, geo.size.width * clamped))
                    }
                }
            }
            .frame(height: 5)
            .purahRecessedWell(cornerRadius: 2.5, accentColor: tint)
        }
        .padding(.horizontal, isInteractive ? 9 : 2)
        .padding(.vertical, isInteractive ? 7 : 3)

        if let actionId, !actionId.isEmpty {
            return AnyView(
                Button {
                    onAction(actionId)
                } label: {
                    rowContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidCardBackground(
                            cornerRadius: CGFloat(currentTokens.geometry.controlRadius),
                            strokeColor: tint.opacity(0.50)
                        )
                }
                .buttonStyle(.tactile)
                .help(title)
            )
        }
        return AnyView(rowContent)
    }

    @ViewBuilder
    private func renderButton(
        id: String,
        title: String,
        systemIcon: String?,
        subtitle: String?,
        style: PurahDeclarativeNode.ButtonStyle,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?,
        help: String?,
        fillWidth: Bool
    ) -> some View {
        let currentTokens = tokens
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        let radius = CGFloat(currentTokens.geometry.controlRadius)
        let resolvedHelp = help ?? (title.isEmpty ? id : title)

        let label = HStack(spacing: 4.5) {
            if let systemIcon, !systemIcon.isEmpty {
                Image(systemName: systemIcon)
                    .font(.system(size: 10, weight: .semibold))
            }
            if !title.isEmpty || (subtitle != nil && !(subtitle?.isEmpty ?? true)) {
                VStack(alignment: .leading, spacing: 1) {
                    if !title.isEmpty {
                        Text(title)
                            .font(currentTokens.bodyFont(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(currentTokens.bodyFont(size: 9, weight: .regular))
                            .opacity(0.78)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .frame(maxWidth: fillWidth ? .infinity : nil)

        switch style {
        case .standard:
            Button {
                onAction(id)
            } label: {
                label.foregroundColor(currentTokens.hudPrimaryInk)
            }
            .buttonStyle(TactileKeycapButtonStyle(cornerRadius: radius))
            .help(resolvedHelp)
            .accessibilityLabel(title.isEmpty ? resolvedHelp : title)

        case .accent:
            Button {
                onAction(id)
            } label: {
                label.foregroundColor(tint.adaptiveInk(for: colorScheme))
            }
            .buttonStyle(
                TactileKeycapButtonStyle(
                    cornerRadius: radius,
                    fillColor: tint.opacity(currentTokens.isDark ? 0.22 : 0.14),
                    borderColor: tint.opacity(currentTokens.isDark ? 0.55 : 0.45)
                )
            )
            .help(resolvedHelp)
            .accessibilityLabel(title.isEmpty ? resolvedHelp : title)

        case .destructive:
            Button {
                onAction(id)
            } label: {
                label.foregroundColor(currentTokens.destructiveInk.adaptiveInk(for: colorScheme))
            }
            .buttonStyle(
                TactileKeycapButtonStyle(
                    cornerRadius: radius,
                    fillColor: currentTokens.dangerAccent.opacity(currentTokens.isDark ? 0.20 : 0.12),
                    borderColor: currentTokens.dangerAccent.opacity(0.45)
                )
            )
            .help(resolvedHelp)
            .accessibilityLabel(title.isEmpty ? resolvedHelp : title)

        case .ghost:
            let hasExplicitColor = tone != nil || (colorHex != nil && !(colorHex?.isEmpty ?? true))
            let fgColor = hasExplicitColor
                ? tint.adaptiveInk(for: colorScheme)
                : currentTokens.hudSecondaryInk
            Button {
                onAction(id)
            } label: {
                label
                    .foregroundColor(fgColor)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(currentTokens.controlFill.opacity(0.55))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(
                                currentTokens.hairlineBorder,
                                lineWidth: max(0.5, CGFloat(currentTokens.geometry.borderWidth) * 0.75)
                            )
                    )
            }
            .buttonStyle(.tactile)
            .help(resolvedHelp)
            .accessibilityLabel(title.isEmpty ? resolvedHelp : title)
        }
    }

    private func renderToggle(
        id: String,
        title: String,
        subtitle: String?,
        isOn: Bool,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?
    ) -> some View {
        let currentTokens = tokens
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(currentTokens.bodyFont(size: 11, weight: .medium))
                    .foregroundColor(currentTokens.hudPrimaryInk)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(currentTokens.bodyFont(size: 9.5, weight: .regular))
                        .foregroundColor(currentTokens.hudSecondaryInk)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { newVal in
                    onValueAction(id, newVal ? "true" : "false")
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .tint(tint)
            .accessibilityLabel(PurahA11y.rowLabel(title, detail: subtitle))
            .help(subtitle ?? title)
        }
        .padding(.vertical, 2)
    }

    private func renderRangeControl(
        id: String,
        title: String,
        value: Double,
        minVal: Double,
        maxVal: Double,
        step: Double?,
        trailing: String?,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?
    ) -> some View {
        let currentTokens = tokens
        let safeMin = minVal.isFinite ? minVal : 0.0
        let safeMax = (maxVal.isFinite && maxVal > safeMin) ? maxVal : (safeMin + 1.0)
        let clamped = Swift.min(Swift.max(value.isFinite ? value : safeMin, safeMin), safeMax)
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        let badge = trailing ?? String(format: "%.2g", clamped)
        let binding = Binding<Double>(
            get: { clamped },
            set: { newVal in
                onValueAction(id, String(newVal))
            }
        )

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(currentTokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(currentTokens.hudPrimaryInk)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(badge)
                    .font(currentTokens.monoFont(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(tint.adaptiveInk(for: colorScheme))
                    .lineLimit(1)
            }
            if let step, step.isFinite, step > 0, step <= (safeMax - safeMin) {
                Slider(value: binding, in: safeMin...safeMax, step: step)
                    .controlSize(.small)
                    .tint(tint)
                    .accessibilityLabel(title)
                    .accessibilityValue(badge)
                    .help(title)
            } else {
                Slider(value: binding, in: safeMin...safeMax)
                    .controlSize(.small)
                    .tint(tint)
                    .accessibilityLabel(title)
                    .accessibilityValue(badge)
                    .help(title)
            }
        }
        .padding(.vertical, 2)
    }

    private func renderPicker(
        id: String,
        title: String?,
        selectedId: String,
        options: [PurahDeclarativeNode.PickerOption],
        help: String?
    ) -> some View {
        let currentTokens = tokens
        let radius = CGFloat(currentTokens.geometry.controlRadius)
        let selectedOption = options.first(where: { $0.id == selectedId }) ?? options.first
        let selectedTitle = selectedOption?.title ?? selectedId
        let entries: [PurahDropdownEntry] = options.map { option in
            .item(PurahDropdownItem(
                id: option.id,
                title: option.title,
                systemImage: option.systemIcon,
                isSelected: option.id == selectedId,
                action: {
                    onValueAction(id, option.id)
                }
            ))
        }
        let resolvedHelp = help ?? title ?? selectedTitle

        return HStack(spacing: 8) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(currentTokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(currentTokens.hudPrimaryInk)
                    .lineLimit(1)
                Spacer(minLength: 6)
            }

            PurahDropdown(
                entries: entries,
                presentation: .inline(expandsUpward: false, alignTrailing: title != nil),
                panelWidth: 176,
                triggerHeight: 24,
                tokensOverride: currentTokens
            ) {
                HStack(spacing: 5) {
                    if let icon = selectedOption?.systemIcon, !icon.isEmpty {
                        Image(systemName: icon)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(accentColor.adaptiveInk(for: colorScheme))
                    }
                    Text(selectedTitle)
                        .font(currentTokens.bodyFont(size: 10.5, weight: .medium))
                        .foregroundColor(currentTokens.hudPrimaryInk)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(currentTokens.hudSecondaryInk)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(currentTokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            currentTokens.cardBorder,
                            lineWidth: max(0.5, CGFloat(currentTokens.geometry.borderWidth))
                        )
                )
            }
            .help(resolvedHelp)
            .accessibilityLabel(title ?? selectedTitle)
        }
    }

    @ViewBuilder
    private func renderImage(
        systemIcon: String?,
        assetPath: String?,
        width: Double?,
        height: Double?,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?,
        accessibilityLabel: String?
    ) -> some View {
        let currentTokens = tokens
        let radius = CGFloat(currentTokens.geometry.controlRadius)
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        let resolvedW = width.map { CGFloat(Swift.min(Swift.max($0, 10), 260)) }
        let resolvedH = height.map { CGFloat(Swift.min(Swift.max($0, 10), 200)) }

        if let assetPath, !assetPath.isEmpty {
            if let pluginDirectoryURL,
               let safeURL = PurahJSCapabilityPolicy.resolveSafePluginAssetURL(
                   relativePath: assetPath,
                   in: pluginDirectoryURL
               ),
               let nsImage = NSImage(contentsOf: safeURL) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: resolvedW, height: resolvedH ?? 48)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(
                                currentTokens.hairlineBorder,
                                lineWidth: max(0.5, CGFloat(currentTokens.geometry.borderWidth) * 0.75)
                            )
                    )
                    .accessibilityLabel(accessibilityLabel ?? safeURL.deletingPathExtension().lastPathComponent)
            } else if let systemIcon, !systemIcon.isEmpty {
                Image(systemName: systemIcon)
                    .font(.system(size: resolvedH ?? 16, weight: .semibold))
                    .foregroundColor(tint.adaptiveInk(for: colorScheme))
                    .frame(width: resolvedW, height: resolvedH)
                    .accessibilityLabel(accessibilityLabel ?? systemIcon)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(currentTokens.hudSecondaryInk)
                    .frame(width: resolvedW ?? 24, height: resolvedH ?? 24)
                    .accessibilityLabel(accessibilityLabel ?? "Unavailable image")
            }
        } else if let systemIcon, !systemIcon.isEmpty {
            Image(systemName: systemIcon)
                .font(.system(size: resolvedH ?? 16, weight: .semibold))
                .foregroundColor(tint.adaptiveInk(for: colorScheme))
                .frame(width: resolvedW, height: resolvedH)
                .accessibilityLabel(accessibilityLabel ?? systemIcon)
        }
    }

    private func renderMarkdown(
        text: String,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?,
        lineLimit: Int?
    ) -> some View {
        let currentTokens = tokens
        let hasExplicitColor = tone != nil || (colorHex != nil && !(colorHex?.isEmpty ?? true))
        let ink = hasExplicitColor
            ? resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens).adaptiveInk(for: colorScheme)
            : currentTokens.hudPrimaryInk
        let lines = text.components(separatedBy: .newlines)

        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, rawLine in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Spacer().frame(height: 2)
                } else if trimmed.hasPrefix("### ") {
                    Text(sanitizedInlineMarkdown(String(trimmed.dropFirst(4))))
                        .font(currentTokens.displayFont(size: 11, weight: .semibold))
                        .foregroundColor(ink)
                        .lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: lineLimit == nil)
                } else if trimmed.hasPrefix("## ") {
                    Text(sanitizedInlineMarkdown(String(trimmed.dropFirst(3))))
                        .font(currentTokens.displayFont(size: 11.5, weight: .semibold))
                        .foregroundColor(ink)
                        .lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: lineLimit == nil)
                } else if trimmed.hasPrefix("# ") {
                    Text(sanitizedInlineMarkdown(String(trimmed.dropFirst(2))))
                        .font(currentTokens.displayFont(size: 12.5, weight: .bold))
                        .foregroundColor(ink)
                        .lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: lineLimit == nil)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    HStack(alignment: .top, spacing: 5) {
                        Text("•")
                            .font(currentTokens.bodyFont(size: 10.5, weight: .bold))
                            .foregroundColor(accentColor.adaptiveInk(for: colorScheme))
                        Text(sanitizedInlineMarkdown(String(trimmed.dropFirst(2))))
                            .font(currentTokens.bodyFont(size: 10.5, weight: .regular))
                            .foregroundColor(ink)
                            .lineLimit(lineLimit)
                            .fixedSize(horizontal: false, vertical: lineLimit == nil)
                    }
                } else {
                    Text(sanitizedInlineMarkdown(rawLine))
                        .font(currentTokens.bodyFont(size: 10.5, weight: .regular))
                        .foregroundColor(ink)
                        .lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: lineLimit == nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(accentColor.adaptiveInk(for: colorScheme))
    }

    private func sanitizedInlineMarkdown(_ source: String) -> AttributedString {
        var parsed: AttributedString
        if let attributed = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            parsed = attributed
        } else {
            return AttributedString(source)
        }

        // Strip any link attributes whose scheme violates PurahJSCapabilityPolicy.
        for run in parsed.runs {
            if let linkURL = run.link {
                if case .failure = PurahJSCapabilityPolicy.validateOpenURL(
                    linkURL.absoluteString,
                    allowedURLSchemes: allowedURLSchemes
                ) {
                    parsed[run.range].link = nil
                }
            }
        }
        return parsed
    }

    private func renderLink(
        title: String,
        url: String,
        systemIcon: String?,
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?,
        help: String?
    ) -> some View {
        let currentTokens = tokens
        let tint = resolvedTint(tone: tone, colorHex: colorHex, tokens: currentTokens)
        let validation = PurahJSCapabilityPolicy.validateOpenURL(url, allowedURLSchemes: allowedURLSchemes)
        let validURL: URL?
        if case .success(let resolved) = validation {
            validURL = resolved
        } else {
            validURL = nil
        }

        return Button {
            guard let validURL else { return }
            if let onOpenURL {
                onOpenURL(validURL)
            } else if !PurahWorkspaceStore.isTestingEnvironment {
                NSWorkspace.shared.open(validURL)
            }
        } label: {
            HStack(spacing: 4.5) {
                if let systemIcon, !systemIcon.isEmpty {
                    Image(systemName: systemIcon)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(currentTokens.bodyFont(size: 10.5, weight: .medium))
                    .underline(validURL != nil)
                    .lineLimit(1)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .opacity(0.75)
            }
            .foregroundColor(
                validURL != nil
                    ? tint.adaptiveInk(for: colorScheme)
                    : currentTokens.hudSecondaryInk.opacity(0.6)
            )
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .disabled(validURL == nil)
        .help(help ?? (validURL?.absoluteString ?? "Blocked URL"))
        .accessibilityLabel(title)
    }

    // MARK: - Helpers

    private func resolvedTint(
        tone: PurahDeclarativeNode.Tone?,
        colorHex: String?,
        tokens: PurahSurfaceTokens
    ) -> Color {
        if ThemeManager.shared.forceMonochromePods {
            switch tone {
            case .danger: return tokens.dangerAccent
            case .neutral: return tokens.hudSecondaryInk
            default: return tokens.primaryAccent
            }
        }
        if let tone {
            switch tone {
            case .accent: return accentColor
            case .success: return tokens.successAccent
            case .warning: return tokens.warningAccent
            case .danger: return tokens.dangerAccent
            case .neutral: return tokens.hudSecondaryInk
            }
        }
        if let colorHex, !colorHex.isEmpty {
            return Color(hex: colorHex)
        }
        return accentColor
    }

    private func resolveHorizontalAlignment(_ raw: String?) -> HorizontalAlignment {
        switch raw?.lowercased() {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    private func resolveVerticalAlignment(_ raw: String?) -> VerticalAlignment {
        switch raw?.lowercased() {
        case "top": return .top
        case "bottom": return .bottom
        default: return .center
        }
    }
}

@MainActor
private struct PurahDeclarativeTextFieldView: View {
    let id: String
    let value: String
    let placeholder: String?
    let label: String?
    let submitActionId: String?
    let accentColor: Color
    let onValueAction: (String, String) -> Void

    @State private var draft: String
    @Environment(\.colorScheme) private var colorScheme

    init(
        id: String,
        value: String,
        placeholder: String?,
        label: String?,
        submitActionId: String?,
        accentColor: Color,
        onValueAction: @escaping (String, String) -> Void
    ) {
        self.id = id
        self.value = value
        self.placeholder = placeholder
        self.label = label
        self.submitActionId = submitActionId
        self.accentColor = accentColor
        self.onValueAction = onValueAction
        _draft = State(initialValue: value)
    }

    private var tokens: PurahSurfaceTokens {
        _ = ThemeManager.shared.activeThemePackId
        _ = ThemeManager.shared.forceMonochromePods
        return ThemeManager.shared.surfaceTokens(for: colorScheme)
    }

    var body: some View {
        let currentTokens = tokens
        let radius = CGFloat(currentTokens.geometry.controlRadius)
        let resolvedLabel = label ?? placeholder ?? id

        VStack(alignment: .leading, spacing: 3) {
            if let label, !label.isEmpty {
                Text(label)
                    .font(currentTokens.bodyFont(size: 10, weight: .medium))
                    .foregroundColor(currentTokens.hudSecondaryInk)
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                TextField(placeholder ?? "", text: $draft)
                    .textFieldStyle(.plain)
                    .font(currentTokens.bodyFont(size: 10.5, weight: .regular))
                    .foregroundColor(currentTokens.hudPrimaryInk)
                    .accessibilityLabel(resolvedLabel)
                    .onSubmit {
                        onValueAction(submitActionId ?? id, draft)
                    }
                    .onChange(of: draft) { _, newValue in
                        if newValue != value {
                            onValueAction(id, newValue)
                        }
                    }

                if !draft.isEmpty {
                    Button {
                        draft = ""
                        onValueAction(id, "")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(currentTokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("help.clearSearch".localized)
                    .accessibilityLabel("help.clearSearch".localized)
                }

                if let submitActionId, !submitActionId.isEmpty {
                    Button {
                        onValueAction(submitActionId, draft)
                    } label: {
                        Image(systemName: "arrow.turn.down.left")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(accentColor.adaptiveInk(for: colorScheme))
                    }
                    .buttonStyle(.plain)
                    .help(resolvedLabel)
                    .accessibilityLabel(resolvedLabel)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(currentTokens.recessedWellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        currentTokens.cardBorder,
                        lineWidth: max(0.5, CGFloat(currentTokens.geometry.borderWidth))
                    )
            )
        }
        .onChange(of: value) { _, newValue in
            if draft != newValue {
                draft = newValue
            }
        }
    }
}
