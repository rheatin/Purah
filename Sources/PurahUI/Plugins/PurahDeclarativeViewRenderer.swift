// Sources/PurahUI/Plugins/PurahDeclarativeViewRenderer.swift
import SwiftUI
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
    public let onAction: (String) -> Void
    public let onRetry: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    public init(
        node: PurahDeclarativeNode?,
        runtimeState: PurahJSPluginRuntimeState = .ready,
        accentColor: Color? = nil,
        onAction: @escaping (String) -> Void = { _ in },
        onRetry: (() -> Void)? = nil
    ) {
        self.node = node
        self.runtimeState = runtimeState
        self.accentColor = accentColor
        self.onAction = onAction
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
                    onAction: onAction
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
    let onAction: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        _ = ThemeManager.shared.activeThemePackId
        _ = ThemeManager.shared.forceMonochromePods
        return ThemeManager.shared.surfaceTokens(for: colorScheme)
    }

    var body: some View {
        switch node {
        case .vstack(let spacing, let alignment, let children):
            VStack(alignment: resolveHorizontalAlignment(alignment), spacing: CGFloat(spacing ?? 8)) {
                ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                    PurahDeclarativeNodeView(node: child, accentColor: accentColor, onAction: onAction)
                }
            }

        case .hstack(let spacing, let alignment, let children):
            HStack(alignment: resolveVerticalAlignment(alignment), spacing: CGFloat(spacing ?? 8)) {
                ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                    PurahDeclarativeNodeView(node: child, accentColor: accentColor, onAction: onAction)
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
                PurahDeclarativeNodeView(node: child, accentColor: accentColor, onAction: onAction)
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
