// Sources/PurahUI/Plugins/PurahPluginSettingsSchema.swift
import SwiftUI
import PurahCore

// MARK: - Declarative Setting Option
public struct PurahPluginSettingOption: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

// MARK: - Declarative Setting Item
public struct PurahPluginSettingItem: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var type: String // "toggle", "segmented", "pills", "slider", "stepper", "button", "info", "textField", "secretField"
    public var boolValue: Bool?
    public var stringValue: String?
    public var doubleValue: Double?
    public var minValue: Double?
    public var maxValue: Double?
    public var step: Double?
    public var badgeText: String?
    public var options: [PurahPluginSettingOption]?
    public var buttonTitle: String?
    public var systemIcon: String?
    public var role: String? // "default", "accent", "destructive"
    public var placeholder: String?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        type: String,
        boolValue: Bool? = nil,
        stringValue: String? = nil,
        doubleValue: Double? = nil,
        minValue: Double? = nil,
        maxValue: Double? = nil,
        step: Double? = nil,
        badgeText: String? = nil,
        options: [PurahPluginSettingOption]? = nil,
        buttonTitle: String? = nil,
        systemIcon: String? = nil,
        role: String? = nil,
        placeholder: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.type = type
        self.boolValue = boolValue
        self.stringValue = stringValue
        self.doubleValue = doubleValue
        self.minValue = minValue
        self.maxValue = maxValue
        self.step = step
        self.badgeText = badgeText
        self.options = options
        self.buttonTitle = buttonTitle
        self.systemIcon = systemIcon
        self.role = role
        self.placeholder = placeholder
    }

    // MARK: - Convenience Static Constructors
    public static func toggle(
        id: String,
        title: String,
        subtitle: String? = nil,
        isOn: Bool
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "toggle",
            boolValue: isOn
        )
    }

    public static func segmented(
        id: String,
        title: String,
        subtitle: String? = nil,
        options: [PurahPluginSettingOption],
        selectedId: String
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "segmented",
            stringValue: selectedId,
            options: options
        )
    }

    public static func pills(
        id: String,
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        options: [PurahPluginSettingOption],
        selectedId: String
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "pills",
            stringValue: selectedId,
            badgeText: badgeText,
            options: options
        )
    }

    public static func slider(
        id: String,
        title: String,
        subtitle: String? = nil,
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 1.0,
        badgeText: String? = nil
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "slider",
            doubleValue: value,
            minValue: range.lowerBound,
            maxValue: range.upperBound,
            step: step,
            badgeText: badgeText
        )
    }

    public static func stepper(
        id: String,
        title: String,
        subtitle: String? = nil,
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 1.0,
        badgeText: String? = nil
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "stepper",
            doubleValue: value,
            minValue: range.lowerBound,
            maxValue: range.upperBound,
            step: step,
            badgeText: badgeText
        )
    }

    public static func button(
        id: String,
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        systemIcon: String? = nil,
        role: String? = nil
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "button",
            buttonTitle: buttonTitle,
            systemIcon: systemIcon,
            role: role
        )
    }

    public static func info(
        id: String,
        title: String,
        subtitle: String? = nil,
        valueText: String,
        systemIcon: String? = nil
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "info",
            stringValue: valueText,
            systemIcon: systemIcon
        )
    }

    public static func textField(
        id: String,
        title: String,
        subtitle: String? = nil,
        value: String = "",
        placeholder: String? = nil
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "textField",
            stringValue: value,
            placeholder: placeholder
        )
    }

    public static func secretField(
        id: String,
        title: String,
        subtitle: String? = nil,
        placeholder: String? = nil,
        isConfigured: Bool = false
    ) -> PurahPluginSettingItem {
        PurahPluginSettingItem(
            id: id,
            title: title,
            subtitle: subtitle,
            type: "secretField",
            boolValue: isConfigured,
            placeholder: placeholder
        )
    }
}

// MARK: - Declarative Setting Section
public struct PurahPluginSettingSection: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var icon: String
    public var iconColorHex: String?
    public var items: [PurahPluginSettingItem]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        icon: String = "gearshape.fill",
        iconColorHex: String? = nil,
        items: [PurahPluginSettingItem] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColorHex = iconColorHex
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, icon, iconColorHex, items
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "gearshape.fill"
        iconColorHex = try container.decodeIfPresent(String.self, forKey: .iconColorHex)
        items = try container.decodeIfPresent([PurahPluginSettingItem].self, forKey: .items) ?? []
    }

    public static func decodeList(_ json: String) -> [PurahPluginSettingSection] {
        guard let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([PurahPluginSettingSection].self, from: data)) ?? []
    }
}

// MARK: - Standardized Declarative Settings View
public struct PurahDeclarativeSettingsView: View {
    public let store: PurahWorkspaceStore
    public let pluginId: String?
    public let secretStore: (any SecretStore)?
    public let sectionsProvider: () -> [PurahPluginSettingSection]
    public let onSettingChanged: (String, String) -> Void
    public let onSecretChanged: ((String, Bool) -> Void)?

    @State private var revision: Int = 0
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        store: PurahWorkspaceStore,
        pluginId: String? = nil,
        secretStore: (any SecretStore)? = nil,
        sectionsProvider: @escaping () -> [PurahPluginSettingSection],
        onSettingChanged: @escaping (String, String) -> Void,
        onSecretChanged: ((String, Bool) -> Void)? = nil
    ) {
        self.store = store
        self.pluginId = pluginId
        self.secretStore = secretStore
        self.sectionsProvider = sectionsProvider
        self.onSettingChanged = onSettingChanged
        self.onSecretChanged = onSecretChanged
    }

    public var body: some View {
        let _ = revision
        let sections = sectionsProvider()

        VStack(alignment: .leading, spacing: 14) {
            ForEach(sections) { section in
                PurahPluginSettingsCard(
                    title: section.title,
                    subtitle: section.subtitle,
                    icon: section.icon,
                    iconColor: section.iconColorHex.flatMap { Color(hex: $0) }
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider()
                                    .background(palette.borderColor.opacity(0.2))
                            }
                            renderItem(item)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func renderItem(_ item: PurahPluginSettingItem) -> some View {
        switch item.type {
        case "toggle":
            PurahSettingToggleRow(
                title: item.title,
                subtitle: item.subtitle,
                isOn: Binding(
                    get: { item.boolValue ?? false },
                    set: { newVal in
                        onSettingChanged(item.id, newVal ? "true" : "false")
                        revision += 1
                    }
                )
            )

        case "segmented":
            let selected = item.stringValue ?? (item.options?.first?.id ?? "")
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)

                    if let sub = item.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.caption2)
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                }

                Spacer(minLength: 8)

                if let options = item.options, !options.isEmpty {
                    PurahThemedSegmentedPicker(
                        options: options.map(\.id),
                        selection: Binding(
                            get: { selected },
                            set: { newVal in
                                onSettingChanged(item.id, newVal)
                                revision += 1
                            }
                        ),
                        titleForOption: { id in
                            options.first(where: { $0.id == id })?.title ?? id
                        }
                    )
                    .frame(maxWidth: 220)
                }
            }

        case "pills":
            let selected = item.stringValue ?? (item.options?.first?.id ?? "")
            let options = item.options ?? []
            PurahSettingPillPickerRow(
                title: item.title,
                subtitle: item.subtitle,
                badgeText: item.badgeText,
                options: options.map(\.id),
                selection: Binding(
                    get: { selected },
                    set: { newVal in
                        onSettingChanged(item.id, newVal)
                        revision += 1
                    }
                ),
                titleForOption: { id in
                    options.first(where: { $0.id == id })?.title ?? id
                }
            )

        case "slider":
            let range = (item.minValue ?? 0.0)...(item.maxValue ?? 100.0)
            let step = item.step ?? 1.0
            let currentVal = item.doubleValue ?? range.lowerBound
            PurahThemedSliderRow(
                title: item.title,
                subtitle: item.subtitle,
                value: Binding(
                    get: { currentVal },
                    set: { newVal in
                        onSettingChanged(item.id, String(newVal))
                        revision += 1
                    }
                ),
                range: range,
                step: step,
                valueBadgeText: item.badgeText ?? "\(Int(currentVal))"
            )

        case "stepper":
            let range = (item.minValue ?? 0.0)...(item.maxValue ?? 10000.0)
            let step = item.step ?? 1.0
            let currentVal = item.doubleValue ?? range.lowerBound
            PurahSettingStepperRow(
                title: item.title,
                subtitle: item.subtitle,
                badgeText: item.badgeText ?? "\(Int(currentVal))",
                value: Binding(
                    get: { currentVal },
                    set: { newVal in
                        onSettingChanged(item.id, String(newVal))
                        revision += 1
                    }
                ),
                range: range,
                step: step
            )

        case "button":
            PurahSettingActionRow(
                title: item.title,
                subtitle: item.subtitle,
                buttonTitle: item.buttonTitle ?? item.title,
                systemIcon: item.systemIcon,
                role: item.role
            ) {
                onSettingChanged(item.id, "pressed")
                revision += 1
            }

        case "info":
            PurahSettingInfoRow(
                title: item.title,
                subtitle: item.subtitle,
                valueText: item.stringValue ?? "",
                systemIcon: item.systemIcon
            )

        case "textField":
            PurahSettingTextFieldRow(
                title: item.title,
                subtitle: item.subtitle,
                value: item.stringValue ?? "",
                placeholder: item.placeholder ?? ""
            ) { newValue in
                onSettingChanged(item.id, newValue)
                revision += 1
            }

        case "secretField":
            let activeSecretStore: any SecretStore = secretStore ?? FileSecretStore()
            let scopedKey = JSPluginSandbox.secretStorageKey(
                pluginId: pluginId ?? "external",
                key: item.id
            )
            PurahSettingSecretFieldRow(
                title: item.title,
                subtitle: item.subtitle,
                placeholder: item.placeholder ?? "ai.settings.apiKey".localized,
                secretKey: scopedKey,
                secretStore: activeSecretStore
            ) { isConfigured in
                onSecretChanged?(item.id, isConfigured)
                revision += 1
            }

        default:
            EmptyView()
        }
    }
}

// MARK: - Themed Text Field Setting Row

@MainActor
public struct PurahSettingTextFieldRow: View {
    public let title: String
    public var subtitle: String?
    public let value: String
    public var placeholder: String
    public let onCommit: (String) -> Void

    @State private var draft: String
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        value: String,
        placeholder: String = "",
        onCommit: @escaping (String) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.placeholder = placeholder
        self.onCommit = onCommit
        _draft = State(initialValue: value)
    }

    public var body: some View {
        let currentTokens = tokens
        let radius = CGFloat(currentTokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(currentTokens.bodyFont(size: 11.5, weight: .medium))
                    .foregroundColor(currentTokens.hudPrimaryInk)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(currentTokens.hudSecondaryInk)
                }
            }

            HStack(spacing: 6) {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.plain)
                    .font(currentTokens.bodyFont(size: 11, weight: .regular))
                    .foregroundColor(currentTokens.hudPrimaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(currentTokens.controlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .stroke(currentTokens.cardBorder, lineWidth: currentTokens.geometry.borderWidth)
                    )
                    .accessibilityLabel(PurahA11y.rowLabel(title, detail: subtitle))
                    .onSubmit {
                        onCommit(draft)
                    }

                Button {
                    onCommit(draft)
                } label: {
                    Text("ai.draft.save".localized)
                        .font(currentTokens.bodyFont(size: 10.5, weight: .semibold))
                        .foregroundColor(currentTokens.primaryAccent.adaptiveInk(for: colorScheme))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactileKeycapButtonStyle(
                    cornerRadius: radius,
                    fillColor: currentTokens.primaryAccent.opacity(0.14),
                    borderColor: currentTokens.primaryAccent.opacity(0.40)
                ))
                .disabled(draft == value)
                .help("ai.draft.save".localized)
            }
        }
        .onChange(of: value) { _, newValue in
            if draft != newValue {
                draft = newValue
            }
        }
    }
}

// MARK: - Themed Secret Field Setting Row (Strictly Routed Through SecretStore)

@MainActor
public struct PurahSettingSecretFieldRow: View {
    public let title: String
    public var subtitle: String?
    public var placeholder: String
    public let secretKey: String
    public let secretStore: any SecretStore
    public let onSecretChanged: (Bool) -> Void

    @State private var draft: String
    @State private var isRevealed: Bool = false
    @State private var isStored: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        placeholder: String = "",
        secretKey: String,
        secretStore: any SecretStore,
        onSecretChanged: @escaping (Bool) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.placeholder = placeholder
        self.secretKey = secretKey
        self.secretStore = secretStore
        self.onSecretChanged = onSecretChanged
        let existing = secretStore.secret(forKey: secretKey)
        _draft = State(initialValue: existing ?? "")
        _isStored = State(initialValue: existing != nil)
    }

    public var body: some View {
        let currentTokens = tokens
        let radius = CGFloat(currentTokens.geometry.controlRadius)
        let isEnvProvided = secretStore.isEnvironmentProvided(forKey: secretKey)
        let envName = FileSecretStore.environmentName(forKey: secretKey)
        let storePath = FileSecretStore.defaultFileURL().path
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(currentTokens.bodyFont(size: 11.5, weight: .medium))
                        .foregroundColor(currentTokens.hudPrimaryInk)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundColor(currentTokens.hudSecondaryInk)
                    }
                }

                Spacer(minLength: 6)

                if isStored {
                    Text("plugin.settings.secret.saved".localized)
                        .font(currentTokens.monoFont(size: 9.5, weight: .semibold))
                        .foregroundColor(currentTokens.successAccent.adaptiveInk(for: colorScheme))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(currentTokens.successAccent.opacity(0.14))
                        )
                }
            }

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    if isRevealed {
                        TextField(placeholder, text: $draft)
                            .textFieldStyle(.plain)
                            .font(currentTokens.monoFont(size: 10.5, weight: .regular))
                            .foregroundColor(currentTokens.hudPrimaryInk)
                            .accessibilityLabel(PurahA11y.rowLabel(title, detail: subtitle))
                            .onSubmit { saveSecret() }
                    } else {
                        SecureField(placeholder, text: $draft)
                            .textFieldStyle(.plain)
                            .font(currentTokens.monoFont(size: 10.5, weight: .regular))
                            .foregroundColor(currentTokens.hudPrimaryInk)
                            .accessibilityLabel(PurahA11y.rowLabel(title, detail: subtitle))
                            .onSubmit { saveSecret() }
                    }

                    Button {
                        isRevealed.toggle()
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(currentTokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help((isRevealed ? "plugin.settings.secret.hide" : "plugin.settings.secret.show").localized)
                    .accessibilityLabel((isRevealed ? "plugin.settings.secret.hide" : "plugin.settings.secret.show").localized)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(currentTokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(currentTokens.cardBorder, lineWidth: currentTokens.geometry.borderWidth)
                )

                Button {
                    saveSecret()
                } label: {
                    Text("ai.draft.save".localized)
                        .font(currentTokens.bodyFont(size: 10.5, weight: .semibold))
                        .foregroundColor(currentTokens.primaryAccent.adaptiveInk(for: colorScheme))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                }
                .buttonStyle(TactileKeycapButtonStyle(
                    cornerRadius: radius,
                    fillColor: currentTokens.primaryAccent.opacity(0.14),
                    borderColor: currentTokens.primaryAccent.opacity(0.40)
                ))
                .help("ai.draft.save".localized)

                if isStored {
                    Button {
                        clearSecret()
                    } label: {
                        Text("ai.action.clear".localized)
                            .font(currentTokens.bodyFont(size: 10.5, weight: .medium))
                            .foregroundColor(currentTokens.dangerAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(TactileKeycapButtonStyle(
                        cornerRadius: radius,
                        fillColor: currentTokens.dangerAccent.opacity(0.12),
                        borderColor: currentTokens.dangerAccent.opacity(0.35)
                    ))
                    .help("ai.action.clear".localized)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(String(format: "ai.settings.secretStoredIn".localized, storePath))
                Text(String(
                    format: (isEnvProvided ? "ai.settings.secretOverridden" : "ai.settings.secretOverrideAvailable").localized,
                    envName
                ))
                .textSelection(.enabled)
            }
            .font(.system(size: 9.5))
            .foregroundColor(currentTokens.hudSecondaryInk)
        }
    }

    private func saveSecret() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        secretStore.setSecret(trimmed.isEmpty ? nil : trimmed, forKey: secretKey)
        let storedNow = secretStore.secret(forKey: secretKey) != nil
        isStored = storedNow
        onSecretChanged(storedNow)
    }

    private func clearSecret() {
        draft = ""
        secretStore.setSecret(nil, forKey: secretKey)
        let storedNow = secretStore.secret(forKey: secretKey) != nil
        isStored = storedNow
        onSecretChanged(storedNow)
    }
}
