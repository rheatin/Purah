// Sources/PurahUI/Plugins/PurahDeclarativeViewRenderer.swift
import SwiftUI
import PurahCore

/// Renders a typed `PurahDeclarativeNode` tree into 100% theme-adapted native
/// SwiftUI views routed exclusively through `PurahSurfaceTokens` and
/// `ThemeManager.shared.palette`.
@MainActor
public struct PurahDeclarativeViewRenderer: View {
    public let node: PurahDeclarativeNode?
    public let runtimeState: PurahJSPluginRuntimeState
    public let accentColor: Color
    public let onAction: (String) -> Void
    public let onRetry: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        node: PurahDeclarativeNode?,
        runtimeState: PurahJSPluginRuntimeState = .ready,
        accentColor: Color? = nil,
        onAction: @escaping (String) -> Void = { _ in },
        onRetry: (() -> Void)? = nil
    ) {
        self.node = node
        self.runtimeState = runtimeState
        self.accentColor = accentColor ?? ThemeManager.shared.palette.primaryAccent
        self.onAction = onAction
        self.onRetry = onRetry
    }

    public var body: some View {
        switch runtimeState {
        case .error(let message):
            errorStateCard(message: message)
        case .ready:
            if let node {
                PurahDeclarativeNodeView(
                    node: node,
                    accentColor: accentColor,
                    onAction: onAction
                )
            } else {
                emptyStateCard
            }
        }
    }

    private func errorStateCard(message: String) -> some View {
        let radius = CGFloat(tokens.geometry.cardRadius)
        let borderWidth = max(0.75, CGFloat(tokens.geometry.borderWidth))
        return VStack(alignment: .leading, spacing: 8) {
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
                    .background(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .fill(tokens.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: borderWidth)
                    )
                }
                .buttonStyle(.tactile)
                .help("Retry rendering plugin")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.dangerAccent.opacity(0.45), lineWidth: borderWidth)
        )
    }

    private var emptyStateCard: some View {
        let radius = CGFloat(tokens.geometry.cardRadius)
        let borderWidth = max(0.5, CGFloat(tokens.geometry.borderWidth))
        return HStack(spacing: 6) {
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
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: borderWidth)
        )
    }
}

@MainActor
private struct PurahDeclarativeNodeView: View {
    let node: PurahDeclarativeNode
    let accentColor: Color
    let onAction: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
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

        case .text(let text, let style, let colorHex, let lineLimit):
            renderText(text: text, style: style ?? .body, colorHex: colorHex, lineLimit: lineLimit)

        case .badge(let text, let colorHex):
            renderBadge(text: text, colorHex: colorHex)

        case .metricRing(let value, let unit, let subtitle, let progress, let rightTitle, let rightSubtitle, let colorHex):
            renderMetricRing(
                value: value,
                unit: unit,
                subtitle: subtitle,
                progress: progress,
                rightTitle: rightTitle,
                rightSubtitle: rightSubtitle,
                colorHex: colorHex
            )

        case .barChart(let bars, let height):
            renderBarChart(bars: bars, height: height)

        case .progressRow(let title, let subtitle, let trailing, let progress, let colorHex, let actionId):
            renderProgressRow(
                title: title,
                subtitle: subtitle,
                trailing: trailing,
                progress: progress,
                colorHex: colorHex,
                actionId: actionId
            )

        case .button(let id, let title, let systemIcon, let subtitle, let style, let colorHex, let help):
            renderButton(
                id: id,
                title: title,
                systemIcon: systemIcon,
                subtitle: subtitle,
                style: style ?? .standard,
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
        let radius = CGFloat(tokens.geometry.cardRadius)
        let borderWidth = max(0.5, CGFloat(tokens.geometry.borderWidth))
        return VStack(alignment: .leading, spacing: 8) {
            if title != nil || subtitle != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let title, !title.isEmpty {
                        Text(tokens.uppercaseSectionLabels ? title.uppercased() : title)
                            .font(tokens.displayFont(size: 11.5, weight: .semibold))
                            .tracking(tokens.labelTracking)
                            .foregroundColor(tokens.hudPrimaryInk)
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(tokens.bodyFont(size: 10, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                }
            }

            ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                PurahDeclarativeNodeView(node: child, accentColor: accentColor, onAction: onAction)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: borderWidth)
        )
    }

    private func renderText(
        text: String,
        style: PurahDeclarativeNode.TextStyle,
        colorHex: String?,
        lineLimit: Int?
    ) -> some View {
        let resolvedFont: Font
        let defaultColor: Color
        let tracking: CGFloat

        switch style {
        case .title:
            resolvedFont = tokens.displayFont(size: 14.5, weight: .bold)
            defaultColor = tokens.hudPrimaryInk
            tracking = tokens.titleTracking
        case .headline:
            resolvedFont = tokens.displayFont(size: 12.5, weight: .semibold)
            defaultColor = tokens.hudPrimaryInk
            tracking = tokens.labelTracking
        case .body:
            resolvedFont = tokens.bodyFont(size: 11.5, weight: .regular)
            defaultColor = tokens.hudPrimaryInk
            tracking = 0
        case .caption:
            resolvedFont = tokens.bodyFont(size: 10, weight: .medium)
            defaultColor = tokens.hudSecondaryInk
            tracking = 0
        case .mono:
            resolvedFont = tokens.monoFont(size: 11, weight: .medium)
            defaultColor = tokens.hudPrimaryInk
            tracking = 0
        case .metric:
            resolvedFont = tokens.monoFont(size: 20, weight: .bold)
            defaultColor = tokens.hudPrimaryInk
            tracking = 0
        }

        let ink = colorHex.map { Color(hex: $0).adaptiveInk(for: colorScheme) } ?? defaultColor
        return Text(text)
            .font(resolvedFont)
            .tracking(tracking)
            .foregroundColor(ink)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: lineLimit == nil)
    }

    private func renderBadge(text: String, colorHex: String?) -> some View {
        let tint = resolvedTint(colorHex)
        return Text(text)
            .font(tokens.bodyFont(size: 10, weight: .semibold))
            .foregroundColor(tint.adaptiveInk(for: colorScheme))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(tint.opacity(tokens.isDark ? 0.22 : 0.14))
            )
            .overlay(
                Capsule()
                    .stroke(tint.opacity(0.35), lineWidth: 0.75)
            )
    }

    private func renderMetricRing(
        value: String,
        unit: String?,
        subtitle: String?,
        progress: Double,
        rightTitle: String?,
        rightSubtitle: String?,
        colorHex: String?
    ) -> some View {
        let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
        let tint = resolvedTint(colorHex)
        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(tokens.recessedWellFill, lineWidth: 5)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(value)
                        .font(tokens.monoFont(size: 12.5, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    if let unit, !unit.isEmpty {
                        Text(unit)
                            .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 2) {
                if let rightTitle, !rightTitle.isEmpty {
                    Text(rightTitle)
                        .font(tokens.displayFont(size: 12.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                }
                if let rightSubtitle, !rightSubtitle.isEmpty {
                    Text(rightSubtitle)
                        .font(tokens.bodyFont(size: 10.5, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(2)
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(tokens.bodyFont(size: 10, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func renderBarChart(bars: [PurahDeclarativeNode.BarItem], height: Double?) -> some View {
        let chartHeight = max(24, CGFloat(height ?? 48))
        let barCorner = min(CGFloat(tokens.geometry.controlRadius), 4)
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(bars) { bar in
                let clamped = min(max(bar.ratio.isFinite ? bar.ratio : 0, 0), 1)
                let fillTint = bar.colorHex.map { Color(hex: $0) } ?? accentColor
                VStack(spacing: 3) {
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: barCorner, style: .continuous)
                            .fill(tokens.recessedWellFill)
                            .frame(height: chartHeight)
                        RoundedRectangle(cornerRadius: barCorner, style: .continuous)
                            .fill(fillTint.opacity(bar.isHighlighted ? 0.95 : 0.62))
                            .frame(height: max(clamped > 0 ? 3 : 0, chartHeight * clamped))
                    }
                    Text(bar.label)
                        .font(tokens.bodyFont(size: 9, weight: bar.isHighlighted ? .semibold : .regular))
                        .foregroundColor(bar.isHighlighted ? tokens.hudPrimaryInk : tokens.hudSecondaryInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func renderProgressRow(
        title: String,
        subtitle: String?,
        trailing: String?,
        progress: Double,
        colorHex: String?,
        actionId: String?
    ) -> some View {
        let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
        let tint = resolvedTint(colorHex)
        let rowContent = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(tokens.bodyFont(size: 11, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(tokens.bodyFont(size: 9.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let trailing, !trailing.isEmpty {
                    Text(trailing)
                        .font(tokens.monoFont(size: 10.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }
            }

            Capsule()
                .fill(tokens.recessedWellFill)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(tint)
                            .frame(width: clamped > 0 ? max(4, geo.size.width * clamped) : 0)
                    }
                }
                .frame(height: 5)
        }
        .padding(.vertical, 3)

        if let actionId, !actionId.isEmpty {
            return AnyView(
                Button {
                    onAction(actionId)
                } label: {
                    rowContent
                }
                .buttonStyle(.tactile)
                .help(title)
            )
        }
        return AnyView(rowContent)
    }

    private func renderButton(
        id: String,
        title: String,
        systemIcon: String?,
        subtitle: String?,
        style: PurahDeclarativeNode.ButtonStyle,
        colorHex: String?,
        help: String?,
        fillWidth: Bool
    ) -> some View {
        let tint = resolvedTint(colorHex)
        let radius = CGFloat(tokens.geometry.controlRadius)
        let borderWidth = max(0.5, CGFloat(tokens.geometry.borderWidth))
        let resolvedHelp = help ?? (title.isEmpty ? id : title)

        let bgColor: Color
        let fgColor: Color
        let strokeColor: Color
        switch style {
        case .standard:
            bgColor = tokens.controlFill
            fgColor = tokens.hudPrimaryInk
            strokeColor = tokens.cardBorder
        case .accent:
            bgColor = tint
            fgColor = tint.contrastingSolidInk
            strokeColor = tint.opacity(0.25)
        case .destructive:
            bgColor = tokens.dangerAccent.opacity(tokens.isDark ? 0.22 : 0.14)
            fgColor = tokens.destructiveInk
            strokeColor = tokens.dangerAccent.opacity(0.40)
        case .ghost:
            bgColor = Color.clear
            fgColor = colorHex != nil ? tint.adaptiveInk(for: colorScheme) : tokens.hudPrimaryInk
            strokeColor = tokens.hairlineBorder
        }

        return Button {
            onAction(id)
        } label: {
            HStack(spacing: 5) {
                if let systemIcon, !systemIcon.isEmpty {
                    Image(systemName: systemIcon)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                if !title.isEmpty || (subtitle != nil && !(subtitle?.isEmpty ?? true)) {
                    VStack(alignment: .leading, spacing: 1) {
                        if !title.isEmpty {
                            Text(title)
                                .font(tokens.bodyFont(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                                .opacity(0.8)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .foregroundColor(fgColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(bgColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(strokeColor, lineWidth: borderWidth)
            )
        }
        .buttonStyle(.tactile)
        .help(resolvedHelp)
        .accessibilityLabel(title.isEmpty ? resolvedHelp : title)
    }

    // MARK: - Helpers

    private func resolvedTint(_ colorHex: String?) -> Color {
        if let colorHex, !colorHex.isEmpty {
            return Color(hex: colorHex)
        }
        return accentColor == .clear ? palette.primaryAccent : accentColor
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
