// Sources/PurahCore/Plugins/PurahDeclarativeNode.swift
import Foundation

/// Health state of a sandboxed JavaScript plugin runtime.
public enum PurahJSPluginRuntimeState: Equatable, Sendable {
    case ready
    case error(String)
}

/// Typed, recursive declarative UI tree emitted by JavaScript plugins and
/// rendered natively by Purah through `PurahSurfaceTokens` / `ThemeManager`.
///
/// Decoded at the JS boundary via the flat `"type"` discriminator so malformed
/// or unknown nodes fail closed without touching SwiftUI state.
public indirect enum PurahDeclarativeNode: Codable, Equatable, Sendable {
    public enum TextStyle: String, Codable, Equatable, Sendable, CaseIterable {
        case title
        case headline
        case body
        case caption
        case mono
        case metric
    }

    public enum ButtonStyle: String, Codable, Equatable, Sendable, CaseIterable {
        case standard
        case accent
        case destructive
        case ghost
    }

    /// Theme-adapted semantic color role resolved through `PurahSurfaceTokens`.
    /// Prefer `tone` (or omitting color) over raw `colorHex` so controls follow
    /// every Purah theme pack automatically.
    public enum Tone: String, Codable, Equatable, Sendable, CaseIterable {
        case accent
        case success
        case warning
        case danger
        case neutral
    }

    public struct BarItem: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var label: String
        public var ratio: Double
        public var isHighlighted: Bool
        public var tone: Tone?
        public var colorHex: String?

        public init(
            id: String,
            label: String,
            ratio: Double,
            isHighlighted: Bool = false,
            tone: Tone? = nil,
            colorHex: String? = nil
        ) {
            self.id = id
            self.label = label
            self.ratio = ratio
            self.isHighlighted = isHighlighted
            self.tone = tone
            self.colorHex = colorHex
        }

        enum CodingKeys: String, CodingKey {
            case id, label, ratio, isHighlighted, tone, colorHex
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            label = try container.decode(String.self, forKey: .label)
            ratio = try container.decode(Double.self, forKey: .ratio)
            isHighlighted = try container.decodeIfPresent(Bool.self, forKey: .isHighlighted) ?? false
            tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        }
    }

    public struct ButtonItem: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var systemIcon: String?
        public var subtitle: String?
        public var style: ButtonStyle?
        public var tone: Tone?
        public var colorHex: String?
        public var help: String?

        public init(
            id: String,
            title: String,
            systemIcon: String? = nil,
            subtitle: String? = nil,
            style: ButtonStyle? = nil,
            tone: Tone? = nil,
            colorHex: String? = nil,
            help: String? = nil
        ) {
            self.id = id
            self.title = title
            self.systemIcon = systemIcon
            self.subtitle = subtitle
            self.style = style
            self.tone = tone
            self.colorHex = colorHex
            self.help = help
        }
    }

    public struct PickerOption: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var systemIcon: String?

        public init(id: String, title: String, systemIcon: String? = nil) {
            self.id = id
            self.title = title
            self.systemIcon = systemIcon
        }
    }

    case vstack(spacing: Double? = nil, alignment: String? = nil, children: [PurahDeclarativeNode])
    case hstack(spacing: Double? = nil, alignment: String? = nil, children: [PurahDeclarativeNode])
    case card(title: String? = nil, subtitle: String? = nil, children: [PurahDeclarativeNode])
    case text(text: String, style: TextStyle? = nil, tone: Tone? = nil, colorHex: String? = nil, lineLimit: Int? = nil)
    case badge(text: String, tone: Tone? = nil, colorHex: String? = nil)
    case metricRing(
        value: String,
        unit: String? = nil,
        subtitle: String? = nil,
        progress: Double,
        rightTitle: String? = nil,
        rightSubtitle: String? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil
    )
    case barChart(bars: [BarItem], height: Double? = nil)
    case progressRow(
        title: String,
        subtitle: String? = nil,
        trailing: String? = nil,
        progress: Double,
        tone: Tone? = nil,
        colorHex: String? = nil,
        actionId: String? = nil
    )
    case button(
        id: String,
        title: String,
        systemIcon: String? = nil,
        subtitle: String? = nil,
        style: ButtonStyle? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        help: String? = nil
    )
    case buttonRow(items: [ButtonItem])
    case textField(
        id: String,
        value: String = "",
        placeholder: String? = nil,
        label: String? = nil,
        submitActionId: String? = nil
    )
    case toggle(
        id: String,
        title: String,
        subtitle: String? = nil,
        isOn: Bool,
        tone: Tone? = nil,
        colorHex: String? = nil
    )
    case slider(
        id: String,
        title: String,
        value: Double,
        min: Double = 0.0,
        max: Double = 1.0,
        step: Double? = nil,
        trailing: String? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil
    )
    case picker(
        id: String,
        title: String? = nil,
        selectedId: String,
        options: [PickerOption],
        help: String? = nil
    )
    case image(
        systemIcon: String? = nil,
        assetPath: String? = nil,
        width: Double? = nil,
        height: Double? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        accessibilityLabel: String? = nil
    )
    case markdown(
        text: String,
        tone: Tone? = nil,
        colorHex: String? = nil,
        lineLimit: Int? = nil
    )
    case link(
        title: String,
        url: String,
        systemIcon: String? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        help: String? = nil
    )
    case divider
    case spacer(minLength: Double? = nil)

    // MARK: - Codable

    private enum NodeType: String, Codable {
        case vstack
        case hstack
        case card
        case text
        case badge
        case metricRing
        case barChart
        case progressRow
        case button
        case buttonRow
        case textField
        case toggle
        case slider
        case picker
        case image
        case markdown
        case link
        case divider
        case spacer
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case spacing
        case alignment
        case children
        case title
        case subtitle
        case text
        case style
        case tone
        case colorHex
        case lineLimit
        case value
        case unit
        case progress
        case rightTitle
        case rightSubtitle
        case bars
        case height
        case trailing
        case actionId
        case id
        case systemIcon
        case help
        case items
        case minLength
        case placeholder
        case label
        case submitActionId
        case isOn
        case min
        case max
        case step
        case selectedId
        case options
        case assetPath
        case width
        case accessibilityLabel
        case url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let typeString = try container.decode(String.self, forKey: .type)
        guard let kind = NodeType(rawValue: typeString) else {
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown PurahDeclarativeNode type '\(typeString)'"
            )
        }

        switch kind {
        case .vstack:
            let spacing = try container.decodeIfPresent(Double.self, forKey: .spacing)
            let alignment = try container.decodeIfPresent(String.self, forKey: .alignment)
            let children = try container.decodeIfPresent([PurahDeclarativeNode].self, forKey: .children) ?? []
            self = .vstack(spacing: spacing, alignment: alignment, children: children)

        case .hstack:
            let spacing = try container.decodeIfPresent(Double.self, forKey: .spacing)
            let alignment = try container.decodeIfPresent(String.self, forKey: .alignment)
            let children = try container.decodeIfPresent([PurahDeclarativeNode].self, forKey: .children) ?? []
            self = .hstack(spacing: spacing, alignment: alignment, children: children)

        case .card:
            let title = try container.decodeIfPresent(String.self, forKey: .title)
            let subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
            let children = try container.decodeIfPresent([PurahDeclarativeNode].self, forKey: .children) ?? []
            self = .card(title: title, subtitle: subtitle, children: children)

        case .text:
            let text = try container.decode(String.self, forKey: .text)
            let style = try container.decodeIfPresent(TextStyle.self, forKey: .style)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            let lineLimit = try container.decodeIfPresent(Int.self, forKey: .lineLimit)
            self = .text(text: text, style: style, tone: tone, colorHex: colorHex, lineLimit: lineLimit)

        case .badge:
            let text = try container.decode(String.self, forKey: .text)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            self = .badge(text: text, tone: tone, colorHex: colorHex)

        case .metricRing:
            let value = try container.decode(String.self, forKey: .value)
            let unit = try container.decodeIfPresent(String.self, forKey: .unit)
            let subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
            let progress = try container.decode(Double.self, forKey: .progress)
            let rightTitle = try container.decodeIfPresent(String.self, forKey: .rightTitle)
            let rightSubtitle = try container.decodeIfPresent(String.self, forKey: .rightSubtitle)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            self = .metricRing(
                value: value,
                unit: unit,
                subtitle: subtitle,
                progress: progress,
                rightTitle: rightTitle,
                rightSubtitle: rightSubtitle,
                tone: tone,
                colorHex: colorHex
            )

        case .barChart:
            let bars = try container.decode([BarItem].self, forKey: .bars)
            let height = try container.decodeIfPresent(Double.self, forKey: .height)
            self = .barChart(bars: bars, height: height)

        case .progressRow:
            let title = try container.decode(String.self, forKey: .title)
            let subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
            let trailing = try container.decodeIfPresent(String.self, forKey: .trailing)
            let progress = try container.decode(Double.self, forKey: .progress)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            let actionId = try container.decodeIfPresent(String.self, forKey: .actionId)
            self = .progressRow(
                title: title,
                subtitle: subtitle,
                trailing: trailing,
                progress: progress,
                tone: tone,
                colorHex: colorHex,
                actionId: actionId
            )

        case .button:
            let id = try container.decode(String.self, forKey: .id)
            let title = try container.decode(String.self, forKey: .title)
            let systemIcon = try container.decodeIfPresent(String.self, forKey: .systemIcon)
            let subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
            let style = try container.decodeIfPresent(ButtonStyle.self, forKey: .style)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            let help = try container.decodeIfPresent(String.self, forKey: .help)
            self = .button(
                id: id,
                title: title,
                systemIcon: systemIcon,
                subtitle: subtitle,
                style: style,
                tone: tone,
                colorHex: colorHex,
                help: help
            )

        case .buttonRow:
            let items = try container.decode([ButtonItem].self, forKey: .items)
            self = .buttonRow(items: items)

        case .textField:
            let id = try container.decode(String.self, forKey: .id)
            let value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
            let placeholder = try container.decodeIfPresent(String.self, forKey: .placeholder)
            let label = try container.decodeIfPresent(String.self, forKey: .label)
            let submitActionId = try container.decodeIfPresent(String.self, forKey: .submitActionId)
            self = .textField(
                id: id,
                value: value,
                placeholder: placeholder,
                label: label,
                submitActionId: submitActionId
            )

        case .toggle:
            let id = try container.decode(String.self, forKey: .id)
            let title = try container.decode(String.self, forKey: .title)
            let subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
            let isOn = try container.decode(Bool.self, forKey: .isOn)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            self = .toggle(
                id: id,
                title: title,
                subtitle: subtitle,
                isOn: isOn,
                tone: tone,
                colorHex: colorHex
            )

        case .slider:
            let id = try container.decode(String.self, forKey: .id)
            let title = try container.decode(String.self, forKey: .title)
            let value = try container.decode(Double.self, forKey: .value)
            let minVal = try container.decodeIfPresent(Double.self, forKey: .min) ?? 0.0
            let maxVal = try container.decodeIfPresent(Double.self, forKey: .max) ?? 1.0
            let step = try container.decodeIfPresent(Double.self, forKey: .step)
            let trailing = try container.decodeIfPresent(String.self, forKey: .trailing)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            self = .slider(
                id: id,
                title: title,
                value: value,
                min: minVal,
                max: maxVal,
                step: step,
                trailing: trailing,
                tone: tone,
                colorHex: colorHex
            )

        case .picker:
            let id = try container.decode(String.self, forKey: .id)
            let title = try container.decodeIfPresent(String.self, forKey: .title)
            let selectedId = try container.decode(String.self, forKey: .selectedId)
            let options = try container.decode([PickerOption].self, forKey: .options)
            let help = try container.decodeIfPresent(String.self, forKey: .help)
            self = .picker(
                id: id,
                title: title,
                selectedId: selectedId,
                options: options,
                help: help
            )

        case .image:
            let systemIcon = try container.decodeIfPresent(String.self, forKey: .systemIcon)
            let assetPath = try container.decodeIfPresent(String.self, forKey: .assetPath)
            let hasIcon = systemIcon.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            let hasAsset = assetPath.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            guard hasIcon || hasAsset else {
                throw DecodingError.dataCorruptedError(
                    forKey: .type,
                    in: container,
                    debugDescription: "PurahDeclarativeNode.image requires either 'systemIcon' or 'assetPath'."
                )
            }
            let width = try container.decodeIfPresent(Double.self, forKey: .width)
            let height = try container.decodeIfPresent(Double.self, forKey: .height)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            let accessibilityLabel = try container.decodeIfPresent(String.self, forKey: .accessibilityLabel)
            self = .image(
                systemIcon: systemIcon,
                assetPath: assetPath,
                width: width,
                height: height,
                tone: tone,
                colorHex: colorHex,
                accessibilityLabel: accessibilityLabel
            )

        case .markdown:
            let text = try container.decode(String.self, forKey: .text)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            let lineLimit = try container.decodeIfPresent(Int.self, forKey: .lineLimit)
            self = .markdown(text: text, tone: tone, colorHex: colorHex, lineLimit: lineLimit)

        case .link:
            let title = try container.decode(String.self, forKey: .title)
            let url = try container.decode(String.self, forKey: .url)
            let systemIcon = try container.decodeIfPresent(String.self, forKey: .systemIcon)
            let tone = try container.decodeIfPresent(Tone.self, forKey: .tone)
            let colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
            let help = try container.decodeIfPresent(String.self, forKey: .help)
            self = .link(
                title: title,
                url: url,
                systemIcon: systemIcon,
                tone: tone,
                colorHex: colorHex,
                help: help
            )

        case .divider:
            self = .divider

        case .spacer:
            let minLength = try container.decodeIfPresent(Double.self, forKey: .minLength)
            self = .spacer(minLength: minLength)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .vstack(let spacing, let alignment, let children):
            try container.encode(NodeType.vstack.rawValue, forKey: .type)
            try container.encodeIfPresent(spacing, forKey: .spacing)
            try container.encodeIfPresent(alignment, forKey: .alignment)
            try container.encode(children, forKey: .children)

        case .hstack(let spacing, let alignment, let children):
            try container.encode(NodeType.hstack.rawValue, forKey: .type)
            try container.encodeIfPresent(spacing, forKey: .spacing)
            try container.encodeIfPresent(alignment, forKey: .alignment)
            try container.encode(children, forKey: .children)

        case .card(let title, let subtitle, let children):
            try container.encode(NodeType.card.rawValue, forKey: .type)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encode(children, forKey: .children)

        case .text(let text, let style, let tone, let colorHex, let lineLimit):
            try container.encode(NodeType.text.rawValue, forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(style, forKey: .style)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(lineLimit, forKey: .lineLimit)

        case .badge(let text, let tone, let colorHex):
            try container.encode(NodeType.badge.rawValue, forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)

        case .metricRing(let value, let unit, let subtitle, let progress, let rightTitle, let rightSubtitle, let tone, let colorHex):
            try container.encode(NodeType.metricRing.rawValue, forKey: .type)
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(unit, forKey: .unit)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encode(progress, forKey: .progress)
            try container.encodeIfPresent(rightTitle, forKey: .rightTitle)
            try container.encodeIfPresent(rightSubtitle, forKey: .rightSubtitle)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)

        case .barChart(let bars, let height):
            try container.encode(NodeType.barChart.rawValue, forKey: .type)
            try container.encode(bars, forKey: .bars)
            try container.encodeIfPresent(height, forKey: .height)

        case .progressRow(let title, let subtitle, let trailing, let progress, let tone, let colorHex, let actionId):
            try container.encode(NodeType.progressRow.rawValue, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encodeIfPresent(trailing, forKey: .trailing)
            try container.encode(progress, forKey: .progress)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(actionId, forKey: .actionId)

        case .button(let id, let title, let systemIcon, let subtitle, let style, let tone, let colorHex, let help):
            try container.encode(NodeType.button.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encodeIfPresent(systemIcon, forKey: .systemIcon)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encodeIfPresent(style, forKey: .style)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(help, forKey: .help)

        case .buttonRow(let items):
            try container.encode(NodeType.buttonRow.rawValue, forKey: .type)
            try container.encode(items, forKey: .items)

        case .textField(let id, let value, let placeholder, let label, let submitActionId):
            try container.encode(NodeType.textField.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(placeholder, forKey: .placeholder)
            try container.encodeIfPresent(label, forKey: .label)
            try container.encodeIfPresent(submitActionId, forKey: .submitActionId)

        case .toggle(let id, let title, let subtitle, let isOn, let tone, let colorHex):
            try container.encode(NodeType.toggle.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encode(isOn, forKey: .isOn)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)

        case .slider(let id, let title, let value, let minVal, let maxVal, let step, let trailing, let tone, let colorHex):
            try container.encode(NodeType.slider.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encode(value, forKey: .value)
            try container.encode(minVal, forKey: .min)
            try container.encode(maxVal, forKey: .max)
            try container.encodeIfPresent(step, forKey: .step)
            try container.encodeIfPresent(trailing, forKey: .trailing)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)

        case .picker(let id, let title, let selectedId, let options, let help):
            try container.encode(NodeType.picker.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encode(selectedId, forKey: .selectedId)
            try container.encode(options, forKey: .options)
            try container.encodeIfPresent(help, forKey: .help)

        case .image(let systemIcon, let assetPath, let width, let height, let tone, let colorHex, let accessibilityLabel):
            try container.encode(NodeType.image.rawValue, forKey: .type)
            try container.encodeIfPresent(systemIcon, forKey: .systemIcon)
            try container.encodeIfPresent(assetPath, forKey: .assetPath)
            try container.encodeIfPresent(width, forKey: .width)
            try container.encodeIfPresent(height, forKey: .height)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(accessibilityLabel, forKey: .accessibilityLabel)

        case .markdown(let text, let tone, let colorHex, let lineLimit):
            try container.encode(NodeType.markdown.rawValue, forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(lineLimit, forKey: .lineLimit)

        case .link(let title, let url, let systemIcon, let tone, let colorHex, let help):
            try container.encode(NodeType.link.rawValue, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encode(url, forKey: .url)
            try container.encodeIfPresent(systemIcon, forKey: .systemIcon)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(help, forKey: .help)

        case .divider:
            try container.encode(NodeType.divider.rawValue, forKey: .type)

        case .spacer(let minLength):
            try container.encode(NodeType.spacer.rawValue, forKey: .type)
            try container.encodeIfPresent(minLength, forKey: .minLength)
        }
    }

    // MARK: - Boundary Decoding Helpers

    /// Hard limits applied before a plugin-supplied tree reaches `JSONDecoder`.
    ///
    /// The decoder recurses, so a deeply nested array or a multi-megabyte
    /// string can exhaust the stack or the frame budget before the first
    /// unknown-node error. The renderer runs on the main actor, which makes
    /// that a visible hang rather than a caught exception. Scanning the raw
    /// JSON first keeps a hostile payload out of the recursive path entirely.
    public static let maximumPayloadBytes = 512 * 1024
    public static let maximumNestingDepth = 32

    static func isWithinBoundary(_ json: String) -> Bool {
        guard json.utf8.count <= maximumPayloadBytes else { return false }

        var depth = 0
        var isInString = false
        var isEscaped = false

        for scalar in json.unicodeScalars {
            if isInString {
                if isEscaped {
                    isEscaped = false
                } else if scalar == "\\" {
                    isEscaped = true
                } else if scalar == "\"" {
                    isInString = false
                }
                continue
            }

            switch scalar {
            case "\"":
                isInString = true
            case "{", "[":
                depth += 1
                if depth > maximumNestingDepth {
                    return false
                }
            case "}", "]":
                depth -= 1
            default:
                break
            }
        }
        return depth == 0 && !isInString
    }

    public static func decode(_ json: String) -> PurahDeclarativeNode? {
        guard isWithinBoundary(json) else { return nil }
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PurahDeclarativeNode.self, from: data)
    }

    public static func decodeList(_ json: String) -> [PurahDeclarativeNode] {
        guard isWithinBoundary(json) else { return [] }
        guard let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([PurahDeclarativeNode].self, from: data)) ?? []
    }
}
