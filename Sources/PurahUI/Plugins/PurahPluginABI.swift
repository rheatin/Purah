// Sources/PurahUI/Plugins/PurahPluginABI.swift
import Foundation

/// Version of the zero-dependency C ABI an external plugin must target.
///
/// Plugins export `purahPluginABIVersion` returning a C string. A missing
/// symbol is treated as legacy ABI 1 so already-built developer plugins keep
/// loading. A declared version outside `supportedMajorVersions` is rejected
/// instead of being called through an incompatible function table.
///
/// The number is the *major* ABI generation, not the app version. It moves
/// only when a change would break a plugin built against an older host.
public enum PurahPluginABI {
    /// What this host advertises in `purahPluginABIVersion`.
    public static let current = "3"

    /// Every plugin generation this host can still speak.
    ///
    /// v1 shipped the composite drawer. v2 added header, settings and stepped
    /// surfaces. v3 added live context, themed tokens and the AI return leg.
    /// All three are additive, so a v1 plugin is still safe to load.
    public static let supportedMajorVersions: ClosedRange<Int> = 1...3

    public static let versionSymbol = PurahPluginABISymbols.version
    public static let manifestSymbol = PurahPluginABISymbols.manifest

    /// Capability names the host advertises in `context.capabilities`.
    ///
    /// A plugin should branch on these instead of guessing from the ABI number
    /// or probing for a symbol. A future host may add a capability without
    /// moving the ABI generation, and a plugin may then use it only when it is
    /// actually present.
    public static let capabilities: [String] = [
        "context.live",
        "context.themeTokens",
        "context.grantedPermissions",
        "drawer.composite",
        "drawer.stepped",
        "drawer.overview",
        "header.accessory",
        "header.trailing",
        "settings.schema",
        "rail.state",
        "rail.dynamicColor",
        "polling.hostTimer",
        "ai.ask",
        "alerts.edge"
    ]

    public static func isCompatible(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let majorText = trimmed.split(separator: ".").first,
              let major = Int(majorText) else {
            return false
        }
        return supportedMajorVersions.contains(major)
    }
}

/// The single source of truth for every symbol the host looks up.
///
/// The loader resolves these constants, so a rename cannot drift from the
/// contract. Tests read the same table to check the example plugin and both
/// development guides, which is what keeps the three copies honest.
///
/// The host owns the 8pt rail bar, the drawer header and its trailing tools.
/// A plugin describes that chrome as JSON and never draws it, so there is no
/// factory symbol for a rail view, header accessory view or trailing view.
/// A plugin that still exports one keeps loading. The host never calls it.
public enum PurahPluginABISymbols {
    public struct Descriptor: Sendable, Hashable {
        public enum Requirement: String, Sendable {
            case required
            case recommended
            case optional
        }

        public let name: String
        public let requirement: Requirement
        /// Whether `Examples/PurahExamplePlugin` must export it. Legacy aliases
        /// and host-only return legs are `false`.
        public let exampleExports: Bool

        public init(name: String, requirement: Requirement, exampleExports: Bool) {
            self.name = name
            self.requirement = requirement
            self.exampleExports = exampleExports
        }
    }

    public static let version = "purahPluginABIVersion"
    public static let manifest = "purahPluginManifestJSON"
    public static let hostActionBridge = "purahSetHostActionBridge"

    public static let railBarState = "purahRailBarStateJSON"

    public static let createDrawerView = "purahCreateDrawerView"
    public static let createDrawerViewWithContext = "purahCreateDrawerViewWithContext"
    public static let updateContext = "purahUpdateContext"

    public static let createSettingsView = "purahCreateSettingsView"
    public static let createSettingsViewWithContext = "purahCreateSettingsViewWithContext"
    public static let settingsSchema = "purahSettingsSchemaJSON"
    public static let onSettingChanged = "purahOnSettingChanged"

    public static let headerAccessory = "purahHeaderAccessoryJSON"
    public static let headerTrailingItems = "purahHeaderTrailingItemsJSON"
    public static let onHeaderAction = "purahOnHeaderAction"

    public static let onRailBarTap = "purahOnRailBarTap"
    public static let onRailBarTapWithContext = "purahOnRailBarTapWithContext"
    public static let onMount = "purahOnMount"
    public static let onUnmount = "purahOnUnmount"

    public static let steppedItems = "purahSteppedItemsJSON"
    public static let createSteppedRowAccessoryWithContext = "purahCreateSteppedRowAccessoryWithContext"
    public static let createSteppedDrawerContentWithContext = "purahCreateSteppedDrawerContentWithContext"
    /// Pre-v2 name. The loader accepts it as an alias of the content factory.
    public static let createSteppedDrawerViewWithContext = "purahCreateSteppedDrawerViewWithContext"
    public static let createOverviewDrawerContentWithContext = "purahCreateOverviewDrawerContentWithContext"
    public static let decomposedPolicy = "purahDecomposedPolicyJSON"

    public static let dynamicBarColor = "purahDynamicBarColorHex"
    public static let dynamicAccentColor = "purahDynamicAccentColorHex"
    public static let onPollingTick = "purahOnPollingTick"
    public static let handleAIResponse = "purahHandleAIResponse"

    public static let all: [Descriptor] = [
        .init(name: manifest, requirement: .required, exampleExports: true),
        .init(name: version, requirement: .recommended, exampleExports: true),
        .init(name: hostActionBridge, requirement: .recommended, exampleExports: false),
        .init(name: createDrawerViewWithContext, requirement: .required, exampleExports: true),
        .init(name: createDrawerView, requirement: .optional, exampleExports: true),
        .init(name: updateContext, requirement: .recommended, exampleExports: true),
        .init(name: railBarState, requirement: .recommended, exampleExports: true),
        .init(name: headerAccessory, requirement: .optional, exampleExports: true),
        .init(name: headerTrailingItems, requirement: .optional, exampleExports: true),
        .init(name: onHeaderAction, requirement: .optional, exampleExports: true),
        .init(name: settingsSchema, requirement: .recommended, exampleExports: false),
        .init(name: onSettingChanged, requirement: .recommended, exampleExports: false),
        .init(name: createSettingsViewWithContext, requirement: .optional, exampleExports: true),
        .init(name: createSettingsView, requirement: .optional, exampleExports: true),
        .init(name: steppedItems, requirement: .optional, exampleExports: true),
        .init(name: decomposedPolicy, requirement: .optional, exampleExports: true),
        .init(name: createSteppedRowAccessoryWithContext, requirement: .optional, exampleExports: true),
        .init(name: createSteppedDrawerContentWithContext, requirement: .optional, exampleExports: true),
        .init(name: createSteppedDrawerViewWithContext, requirement: .optional, exampleExports: false),
        .init(name: createOverviewDrawerContentWithContext, requirement: .optional, exampleExports: true),
        .init(name: onRailBarTapWithContext, requirement: .optional, exampleExports: true),
        .init(name: onRailBarTap, requirement: .optional, exampleExports: true),
        .init(name: onMount, requirement: .optional, exampleExports: true),
        .init(name: onUnmount, requirement: .optional, exampleExports: true),
        .init(name: dynamicBarColor, requirement: .optional, exampleExports: true),
        .init(name: dynamicAccentColor, requirement: .optional, exampleExports: true),
        .init(name: onPollingTick, requirement: .optional, exampleExports: true),
        .init(name: handleAIResponse, requirement: .optional, exampleExports: false)
    ]
}
