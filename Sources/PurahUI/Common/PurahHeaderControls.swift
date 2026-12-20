// Sources/PurahUI/Common/PurahHeaderControls.swift
import SwiftUI
import Observation
import PurahCore

/// The numbers every drawer header control is drawn from.
///
/// Before this existed the header was drawn seven ways at once: five plugins
/// hand-rolled their own chip with font sizes from 7.5 to 9.5pt, corner radii
/// 3 / 3.5 / 4, fill opacities 0.12–0.20 and spacing 2–5. `PurahHeaderMetricsTests`
/// pins these values so a new control cannot quietly start a scale of its own.
public enum PurahHeaderMetrics {
    public static let glyphSize: CGFloat = 11
    public static let hitSize: CGFloat = 20
    public static let buttonCorner: CGFloat = 5
    public static let pillFontSize: CGFloat = 8.5
    public static let pillPaddingH: CGFloat = 5
    public static let pillPaddingV: CGFloat = 1.5
    public static let pillCorner: CGFloat = 4
    public static let pillFill: Double = 0.14
    public static let selectedFill: Double = 0.20
    public static let menuFill: Double = 0.10
    public static let hoverFill: Double = 0.08
    public static let activeFill: Double = 0.16
    public static let groupSpacing: CGFloat = 3
    public static let dividerHeight: CGFloat = 12
    public static let dividerOpacity: Double = 0.12
    public static let disabledOpacity: Double = 0.35
    public static let destructiveHex = "#F87171"
}

/// What a header button does when it is pressed, in colour terms.
public enum PurahHeaderButtonRole: Sendable {
    case normal
    /// Grey at rest; red only while the pointer is on it. A destructive
    /// control that is red all the time is the loudest thing in the header,
    /// and the header is where the eye lands first.
    case destructive
}

/// The one way a drawer header draws a button.
///
/// 20pt hit box, 11pt glyph, hover fill, accent fill when active. Everything
/// in the header row that is not a read-only badge comes from here.
public struct PurahHeaderButton: View {
    private let helpText: String
    private let tint: Color
    private let isActive: Bool
    private let isEmphasized: Bool
    private let role: PurahHeaderButtonRole
    private let action: () -> Void
    private let label: AnyView

    @State private var isHovered = false

    public init<V: View>(
        help: String,
        tint: Color = .accentColor,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        role: PurahHeaderButtonRole = .normal,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> V
    ) {
        self.helpText = help
        self.tint = tint
        self.isActive = isActive
        self.isEmphasized = isEmphasized
        self.role = role
        self.action = action
        self.label = AnyView(label())
    }

    public var body: some View {
        Button(action: action) {
            HeaderChrome(
                tint: tint,
                isActive: isActive,
                isEmphasized: isEmphasized,
                role: role,
                isHovered: $isHovered
            ) { label }
        }
        .buttonStyle(.tactile)
        .fixedSize(horizontal: true, vertical: false)
        .onPurahHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

public extension PurahHeaderButton {
    init(
        systemImage: String,
        help: String,
        tint: Color = .accentColor,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        role: PurahHeaderButtonRole = .normal,
        action: @escaping () -> Void
    ) {
        self.init(
            help: help,
            tint: tint,
            isActive: isActive,
            isEmphasized: isEmphasized,
            role: role,
            action: action
        ) {
            Image(systemName: systemImage)
                .font(.system(size: PurahHeaderMetrics.glyphSize, weight: .medium))
        }
    }
}

/// A menu button with the same chrome as `PurahHeaderButton`.
///
/// The provider pill, the terminal's font menu and the `⋯` overflow all open a
/// menu; only the label differs, so only the label is a parameter.
public struct PurahHeaderMenuButton<Items: View>: View {
    private let helpText: String
    private let tint: Color
    private let isActive: Bool
    private let isEmphasized: Bool
    private let items: Items
    private let label: AnyView

    @State private var isHovered = false

    public init<V: View>(
        help: String,
        tint: Color = .accentColor,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        @ViewBuilder items: () -> Items,
        @ViewBuilder label: () -> V
    ) {
        self.helpText = help
        self.tint = tint
        self.isActive = isActive
        self.isEmphasized = isEmphasized
        self.items = items()
        self.label = AnyView(label())
    }

    public var body: some View {
        Menu {
            items
        } label: {
            HeaderChrome(
                tint: tint,
                isActive: isActive,
                isEmphasized: isEmphasized,
                role: .normal,
                isHovered: $isHovered
            ) { label }
        }
        .purahHeaderMenuStyle()
        .fixedSize()
        .onPurahHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

public extension PurahHeaderMenuButton {
    init(
        systemImage: String,
        help: String,
        tint: Color = .accentColor,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        @ViewBuilder items: () -> Items
    ) {
        self.init(
            help: help,
            tint: tint,
            isActive: isActive,
            isEmphasized: isEmphasized,
            items: items
        ) {
            Image(systemName: systemImage)
                .font(.system(size: PurahHeaderMetrics.glyphSize, weight: .medium))
        }
    }
}

/// A header control whose menu is the app's themed dropdown rather than the
/// AppKit `Menu`. The chrome is identical to `PurahHeaderMenuButton`; only the
/// list surface changes, so a header menu follows the active theme instead of
/// drawing a system popup over it.
public struct PurahHeaderDropdownButton: View {
    private let entries: [PurahDropdownEntry]
    private let helpText: String
    private let tint: Color
    private let isActive: Bool
    private let isEmphasized: Bool
    private let panelWidth: CGFloat
    private let panelMaxHeight: CGFloat
    private let label: AnyView

    @State private var isHovered = false

    public init<V: View>(
        entries: [PurahDropdownEntry],
        help: String,
        tint: Color = .accentColor,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        panelWidth: CGFloat = 190,
        panelMaxHeight: CGFloat = 300,
        @ViewBuilder label: () -> V
    ) {
        self.entries = entries
        self.helpText = help
        self.tint = tint
        self.isActive = isActive
        self.isEmphasized = isEmphasized
        self.panelWidth = panelWidth
        self.panelMaxHeight = panelMaxHeight
        self.label = AnyView(label())
    }

    public var body: some View {
        PurahDropdown(
            entries: entries,
            presentation: .inline(),
            panelWidth: panelWidth,
            panelMaxHeight: panelMaxHeight
        ) {
            HeaderChrome(
                tint: tint,
                isActive: isActive,
                isEmphasized: isEmphasized,
                role: .normal,
                isHovered: $isHovered
            ) { label }
        }
        .fixedSize()
        .onPurahHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

public extension PurahHeaderDropdownButton {
    init(
        systemImage: String,
        entries: [PurahDropdownEntry],
        help: String,
        tint: Color = .accentColor,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        panelWidth: CGFloat = 190,
        panelMaxHeight: CGFloat = 300
    ) {
        self.init(
            entries: entries,
            help: help,
            tint: tint,
            isActive: isActive,
            isEmphasized: isEmphasized,
            panelWidth: panelWidth,
            panelMaxHeight: panelMaxHeight
        ) {
            Image(systemName: systemImage)
                .font(.system(size: PurahHeaderMetrics.glyphSize, weight: .medium))
        }
    }
}

/// Background, colour and hit box shared by the button and the menu button.
private struct HeaderChrome<Content: View>: View {
    let tint: Color
    let isActive: Bool
    let isEmphasized: Bool
    let role: PurahHeaderButtonRole
    @Binding var isHovered: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var effectiveTint: Color {
        tint.adaptiveInk(for: colorScheme)
    }

    private var destructiveColor: Color {
        PurahSurfaceTokens(colorScheme: colorScheme).dangerAccent
    }

    var body: some View {
        content()
            .foregroundColor(foreground)
            .frame(width: PurahHeaderMetrics.hitSize, height: PurahHeaderMetrics.hitSize)
            .background(
                RoundedRectangle(cornerRadius: PurahHeaderMetrics.buttonCorner, style: .continuous)
                    .fill(background)
            )
            .animation(PurahMotionPolicy.fastSpring(reduceMotion: reduceMotion), value: isHovered)
            .animation(PurahMotionPolicy.fastSpring(reduceMotion: reduceMotion), value: isActive)
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        guard isEnabled else { return .secondary.opacity(PurahHeaderMetrics.disabledOpacity) }
        if isActive { return effectiveTint }
        if role == .destructive {
            return destructiveColor.opacity(isHovered ? 1.0 : 0.9)
        }
        if isEmphasized { return effectiveTint }
        return .secondary
    }

    private var background: Color {
        guard isEnabled else { return .clear }
        if isActive { return effectiveTint.opacity(colorScheme == .dark ? PurahHeaderMetrics.activeFill : 0.13) }
        guard isHovered else { return .clear }
        return role == .destructive
            ? destructiveColor.opacity(0.13)
            : tokens.hudPrimaryInk.opacity(PurahHeaderMetrics.hoverFill)
    }
}

/// Background + padding + corner for a header pill, with arbitrary content.
///
/// The terminal's tab strip needs the pill around two buttons (select, close),
/// which is why this is not just a text view.
public struct PurahHeaderChip<Content: View>: View {
    private let tint: Color
    private let isSelected: Bool
    private let content: Content
    @Environment(\.colorScheme) private var colorScheme

    public init(tint: Color, isSelected: Bool = false, @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.isSelected = isSelected
        self.content = content()
    }

    public var body: some View {
        let effectiveTint = tint.adaptiveInk(for: colorScheme)
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        content
            .padding(.horizontal, PurahHeaderMetrics.pillPaddingH)
            .padding(.vertical, PurahHeaderMetrics.pillPaddingV)
            .background(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .fill(effectiveTint.opacity(isSelected ? (colorScheme == .dark ? PurahHeaderMetrics.selectedFill : 0.15) : (colorScheme == .dark ? PurahHeaderMetrics.pillFill : 0.10)))
            )
            .foregroundColor(effectiveTint)
            .contentShape(Rectangle())
    }
}

/// Read-only state in the header: a count, a CPU figure, a track's source.
/// If clicking it does something, it is a button, not a badge.
public struct PurahHeaderBadge: View {
    private let text: String
    private let tint: Color
    private let isSelected: Bool
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(_ text: String, tint: Color, isSelected: Bool = false) {
        self.text = text
        self.tint = tint
        self.isSelected = isSelected
    }

    public var body: some View {
        PurahHeaderChip(tint: tint, isSelected: isSelected) {
            Text(text)
                .font(tokens.monoFont(size: PurahHeaderMetrics.pillFontSize, weight: .semibold))
                .lineLimit(1)
        }
    }
}

/// A text menu label: the same pill as a badge, but it opens a menu.
public struct PurahHeaderMenuLabel: View {
    private let icon: String?
    private let text: String
    private let tint: Color
    private let maxTextWidth: CGFloat?
    private let isEmphasized: Bool

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        text: String,
        icon: String? = nil,
        tint: Color = .primary,
        maxTextWidth: CGFloat? = nil,
        isEmphasized: Bool = false
    ) {
        self.text = text
        self.icon = icon
        self.tint = tint
        self.maxTextWidth = maxTextWidth
        self.isEmphasized = isEmphasized
    }

    public var body: some View {
        let effectiveTint = tint.adaptiveInk(for: colorScheme)
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 8, weight: .medium))
            }
            Text(text)
                .font(tokens.bodyFont(
                    size: PurahHeaderMetrics.pillFontSize,
                    weight: isEmphasized ? .bold : .semibold
                ))
                .lineLimit(1)
                .truncationMode(isEmphasized ? .tail : .middle)
                .frame(maxWidth: maxTextWidth, alignment: .leading)
            Image(systemName: "chevron.down")
                .font(.system(size: 6, weight: .bold))
                .opacity(0.75)
        }
        .padding(.horizontal, PurahHeaderMetrics.pillPaddingH)
        .background(
            Group {
                if isHovered {
                    RoundedRectangle(cornerRadius: PurahHeaderMetrics.pillCorner, style: .continuous)
                        .fill(effectiveTint.opacity(PurahHeaderMetrics.menuFill))
                }
            }
        )
        .foregroundColor(effectiveTint)
        .contentShape(Rectangle())
        .onPurahHover { isHovered = $0 }
    }
}

/// The one Menu style that lets a header pill's `tint` reach its ink.
///
/// `.borderlessButton` repaints the label with the system label colour, so the
/// pill background changes while its text and icon stay grey. This deliberately
/// does not set `fixedSize`, because one caller must remain flexible.
public struct PurahHeaderMenuStyle: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
    }
}

public extension View {
    func purahHeaderMenuStyle() -> some View {
        modifier(PurahHeaderMenuStyle())
    }
}

/// Clusters controls that belong together: 3pt inside a group, a divider
/// (`PurahHeaderDivider`) between groups. `showsSurface` puts a faint plate
/// behind the group when it reads as one control (a segmented cluster) rather
/// than several independent buttons.
public struct PurahHeaderGroup<Content: View>: View {
    private let showsSurface: Bool
    private let content: Content
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(showsSurface: Bool = false, @ViewBuilder content: () -> Content) {
        self.showsSurface = showsSurface
        self.content = content()
    }

    public var body: some View {
        let tokens = self.tokens

        HStack(spacing: PurahHeaderMetrics.groupSpacing) {
            content
        }
        .padding(showsSurface ? 2 : 0)
        .background {
            if showsSurface {
                Color.clear.purahTabRailPlate(tokens)
            }
        }
    }
}

public struct PurahHeaderDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        Rectangle()
            .fill(tokens.hudPrimaryInk.opacity(PurahHeaderMetrics.dividerOpacity))
            .frame(width: 1, height: PurahHeaderMetrics.dividerHeight)
            .padding(.horizontal, 2)
    }
}

// MARK: - Declarative Header Models & Host Renderers

public struct PurahHeaderMenuOption: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var systemIcon: String?
    public var isSelected: Bool
    public var isDisabled: Bool

    public init(
        id: String,
        title: String,
        systemIcon: String? = nil,
        isSelected: Bool = false,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.title = title
        self.systemIcon = systemIcon
        self.isSelected = isSelected
        self.isDisabled = isDisabled
    }

    enum CodingKeys: String, CodingKey {
        case id, title, systemIcon, isSelected, isDisabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        systemIcon = try container.decodeIfPresent(String.self, forKey: .systemIcon)
        isSelected = try container.decodeIfPresent(Bool.self, forKey: .isSelected) ?? false
        isDisabled = try container.decodeIfPresent(Bool.self, forKey: .isDisabled) ?? false
    }
}

public struct PurahHeaderAccessoryDescriptor: Codable, Sendable, Equatable {
    public var text: String
    public var systemIcon: String?
    public var colorHex: String?
    public var isSelected: Bool
    public var isEmphasized: Bool
    public var menuOptions: [PurahHeaderMenuOption]?

    public init(
        text: String,
        systemIcon: String? = nil,
        colorHex: String? = nil,
        isSelected: Bool = false,
        isEmphasized: Bool = false,
        menuOptions: [PurahHeaderMenuOption]? = nil
    ) {
        self.text = text
        self.systemIcon = systemIcon
        self.colorHex = colorHex
        self.isSelected = isSelected
        self.isEmphasized = isEmphasized
        self.menuOptions = menuOptions
    }

    enum CodingKeys: String, CodingKey {
        case text, systemIcon, colorHex, isSelected, isEmphasized, menuOptions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        systemIcon = try container.decodeIfPresent(String.self, forKey: .systemIcon)
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        isSelected = try container.decodeIfPresent(Bool.self, forKey: .isSelected) ?? false
        isEmphasized = try container.decodeIfPresent(Bool.self, forKey: .isEmphasized) ?? false
        menuOptions = try container.decodeIfPresent([PurahHeaderMenuOption].self, forKey: .menuOptions)
    }

    public static func badge(
        _ text: String,
        colorHex: String? = nil,
        isSelected: Bool = false
    ) -> PurahHeaderAccessoryDescriptor {
        PurahHeaderAccessoryDescriptor(
            text: text,
            colorHex: colorHex,
            isSelected: isSelected
        )
    }

    public static func menu(
        text: String,
        systemIcon: String? = nil,
        colorHex: String? = nil,
        isEmphasized: Bool = false,
        options: [PurahHeaderMenuOption]
    ) -> PurahHeaderAccessoryDescriptor {
        PurahHeaderAccessoryDescriptor(
            text: text,
            systemIcon: systemIcon,
            colorHex: colorHex,
            isEmphasized: isEmphasized,
            menuOptions: options
        )
    }

    public static func decode(_ json: String) -> PurahHeaderAccessoryDescriptor? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PurahHeaderAccessoryDescriptor.self, from: data)
    }
}

public struct PurahHeaderTrailingItem: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var systemIcon: String
    public var help: String
    public var colorHex: String?
    public var isActive: Bool
    public var isEmphasized: Bool
    public var isDestructive: Bool
    public var menuOptions: [PurahHeaderMenuOption]?

    public init(
        id: String,
        systemIcon: String,
        help: String,
        colorHex: String? = nil,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        isDestructive: Bool = false,
        menuOptions: [PurahHeaderMenuOption]? = nil
    ) {
        self.id = id
        self.systemIcon = systemIcon
        self.help = help
        self.colorHex = colorHex
        self.isActive = isActive
        self.isEmphasized = isEmphasized
        self.isDestructive = isDestructive
        self.menuOptions = menuOptions
    }

    enum CodingKeys: String, CodingKey {
        case id, systemIcon, help, colorHex, isActive, isEmphasized, isDestructive, menuOptions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        systemIcon = try container.decode(String.self, forKey: .systemIcon)
        help = try container.decode(String.self, forKey: .help)
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        isEmphasized = try container.decodeIfPresent(Bool.self, forKey: .isEmphasized) ?? false
        isDestructive = try container.decodeIfPresent(Bool.self, forKey: .isDestructive) ?? false
        menuOptions = try container.decodeIfPresent([PurahHeaderMenuOption].self, forKey: .menuOptions)
    }

    public static func button(
        id: String,
        systemIcon: String,
        help: String,
        colorHex: String? = nil,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        isDestructive: Bool = false
    ) -> PurahHeaderTrailingItem {
        PurahHeaderTrailingItem(
            id: id,
            systemIcon: systemIcon,
            help: help,
            colorHex: colorHex,
            isActive: isActive,
            isEmphasized: isEmphasized,
            isDestructive: isDestructive
        )
    }

    public static func menu(
        id: String,
        systemIcon: String,
        help: String,
        colorHex: String? = nil,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        options: [PurahHeaderMenuOption]
    ) -> PurahHeaderTrailingItem {
        PurahHeaderTrailingItem(
            id: id,
            systemIcon: systemIcon,
            help: help,
            colorHex: colorHex,
            isActive: isActive,
            isEmphasized: isEmphasized,
            menuOptions: options
        )
    }

    public static func decodeList(_ json: String) -> [PurahHeaderTrailingItem] {
        guard let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([PurahHeaderTrailingItem].self, from: data)) ?? []
    }
}

public struct PurahHostHeaderAccessoryView: View {
    public let descriptor: PurahHeaderAccessoryDescriptor
    public let context: PurahPluginContext
    public let onAction: (String) -> Void

    public init(
        descriptor: PurahHeaderAccessoryDescriptor,
        context: PurahPluginContext,
        onAction: @escaping (String) -> Void = { _ in }
    ) {
        self.descriptor = descriptor
        self.context = context
        self.onAction = onAction
    }

    public var body: some View {
        let tint = descriptor.colorHex.flatMap { Color(hex: $0) } ?? context.accentColor
        if let options = descriptor.menuOptions, !options.isEmpty {
            PurahDropdown(
                entries: Self.entries(from: options, onAction: onAction),
                presentation: .inline(),
                panelWidth: 200,
                panelMaxHeight: 280
            ) {
                PurahHeaderMenuLabel(
                    text: descriptor.text,
                    icon: descriptor.systemIcon,
                    tint: tint,
                    isEmphasized: descriptor.isEmphasized
                )
            }
            .fixedSize()
        } else {
            let badge = PurahHeaderBadge(
                descriptor.text,
                tint: tint,
                isSelected: descriptor.isSelected
            )
            // Short metric/progress pills (e.g. "1150 / 2000", "48%") should stay
            // legible beside multi-word plugin names while trailing host tools
            // (layoutPriority 2) keep top priority. Longer strings (filenames)
            // remain truncatable at priority 0.
            if descriptor.text.count <= 16 {
                badge
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1.5)
            } else {
                badge
            }
        }
    }

    private static func entries(
        from options: [PurahHeaderMenuOption],
        onAction: @escaping (String) -> Void
    ) -> [PurahDropdownEntry] {
        options.map { opt in
            .item(PurahDropdownItem(
                id: opt.id,
                title: opt.title,
                systemImage: opt.systemIcon,
                isSelected: opt.isSelected,
                isDisabled: opt.isDisabled,
                action: { onAction(opt.id) }
            ))
        }
    }
}

public struct PurahHostHeaderTrailingView: View {
    public let items: [PurahHeaderTrailingItem]
    public let context: PurahPluginContext
    public let onAction: (String) -> Void

    public init(
        items: [PurahHeaderTrailingItem],
        context: PurahPluginContext,
        onAction: @escaping (String) -> Void
    ) {
        self.items = items
        self.context = context
        self.onAction = onAction
    }

    public var body: some View {
        PurahHeaderGroup {
            ForEach(items) { item in
                let tint = item.colorHex.flatMap { Color(hex: $0) } ?? context.accentColor
                if let options = item.menuOptions, !options.isEmpty {
                    PurahHeaderDropdownButton(
                        systemImage: item.systemIcon,
                        entries: options.map { opt in
                            .item(PurahDropdownItem(
                                id: opt.id,
                                title: opt.title,
                                systemImage: opt.systemIcon,
                                isSelected: opt.isSelected,
                                isDisabled: opt.isDisabled,
                                action: { onAction(opt.id) }
                            ))
                        },
                        help: item.help,
                        tint: tint,
                        isActive: item.isActive,
                        isEmphasized: item.isEmphasized,
                        panelWidth: 190,
                        panelMaxHeight: 280
                    )
                } else {
                    PurahHeaderButton(
                        systemImage: item.systemIcon,
                        help: item.help,
                        tint: tint,
                        isActive: item.isActive,
                        isEmphasized: item.isEmphasized,
                        role: item.isDestructive ? .destructive : .normal
                    ) {
                        onAction(item.id)
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }
}

// MARK: - Two-Tap Destructive Header Confirmation

/// State machine for two-tap destructive header controls (e.g. Clipboard &
/// DropShelf bulk clear). The first tap arms for `timeout` (default 3s) and
/// notifies `onArm` (haptic + hint toast) without mutating data; a second tap
/// while armed disarms and runs `onConfirm`.
@Observable
@MainActor
public final class PurahTwoTapDestructiveArmer {
    public private(set) var isArmed: Bool = false
    public let timeout: Duration
    @ObservationIgnored private var disarmTask: Task<Void, Never>?

    public init(timeout: Duration = .seconds(3)) {
        self.timeout = timeout
    }

    public func handleTap(onArm: () -> Void, onConfirm: () -> Void) {
        if isArmed {
            disarm()
            onConfirm()
        } else {
            isArmed = true
            onArm()
            disarmTask?.cancel()
            let wait = timeout
            disarmTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled else { return }
                self?.isArmed = false
                self?.disarmTask = nil
            }
        }
    }

    public func disarm() {
        disarmTask?.cancel()
        disarmTask = nil
        isArmed = false
    }
}

/// Header trash button that stays 100% identical to `PurahHeaderButton(..., role: .destructive)`
/// at rest, then morphs into a compact red confirmation capsule on the first tap.
public struct PurahHeaderDestructiveConfirmButton: View {
    public let armer: PurahTwoTapDestructiveArmer
    public let restingHelp: String
    public let armedHelp: String
    public let onArm: () -> Void
    public let onConfirm: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        armer: PurahTwoTapDestructiveArmer,
        restingHelp: String,
        armedHelp: String = "destructive.confirmClearHelp".localized,
        onArm: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self.armer = armer
        self.restingHelp = restingHelp
        self.armedHelp = armedHelp
        self.onArm = onArm
        self.onConfirm = onConfirm
    }

    public var body: some View {
        Group {
            if armer.isArmed {
                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        armer.handleTap(onArm: onArm, onConfirm: onConfirm)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("destructive.tapAgainShort".localized)
                            .font(.system(size: 9.5, weight: .semibold, design: tokens.fontDesign))
                            .lineLimit(1)
                    }
                    .foregroundColor(tokens.dangerAccent.highContrastInk)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(
                        Capsule()
                            .fill(tokens.dangerAccent)
                    )
                    .overlay(
                        Capsule()
                            .stroke(tokens.dangerAccent.opacity(0.45), lineWidth: 0.75)
                    )
                    .fixedSize()
                    .contentShape(Capsule())
                }
                .buttonStyle(.tactile)
                .help(armedHelp)
                .accessibilityLabel(armedHelp)
            } else {
                PurahHeaderButton(
                    systemImage: "trash",
                    help: restingHelp,
                    role: .destructive
                ) {
                    withAnimation(PurahMotionPolicy.microLight) {
                        armer.handleTap(onArm: onArm, onConfirm: onConfirm)
                    }
                }
            }
        }
        .onDisappear {
            armer.disarm()
        }
    }
}
