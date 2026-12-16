// Sources/PurahUI/Plugins/PurahPluginABI.swift
import Foundation
import PurahCore

/// Version of the zero-dependency C ABI an external plugin must target.
///
/// Every plugin must export `purahPluginABIVersion` returning a C string whose
/// major number is in `supportedMajorVersions`. Missing or incompatible
/// versions are rejected before any other symbol is resolved.
///
/// The number is the *major* ABI generation, not the app version. It moves
/// only when a change would break a plugin built against an older host.
public enum PurahPluginABI {
    /// What this host advertises in `purahPluginABIVersion`.
    public static let current = "1"

    /// Plugin ABI major generations this host accepts.
    public static let supportedMajorVersions: ClosedRange<Int> = 1...1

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
        "rail.activity",
        "rail.refresh",
        "polling.hostTimer",
        "ai.ask",
        "ai.context",
        "ai.actions",
        "alerts.edge",
        "alerts.pod",
        "contextMenu.custom",
        "handoff.receive",
        "handoff.send"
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

    public static let createDrawerViewWithContext = "purahCreateDrawerViewWithContext"
    public static let updateContext = "purahUpdateContext"

    public static let createSettingsViewWithContext = "purahCreateSettingsViewWithContext"
    public static let settingsSchema = "purahSettingsSchemaJSON"
    public static let onSettingChanged = "purahOnSettingChanged"

    public static let headerAccessory = "purahHeaderAccessoryJSON"
    public static let headerTrailingItems = "purahHeaderTrailingItemsJSON"
    public static let onHeaderAction = "purahOnHeaderAction"

    public static let onRailBarTapWithContext = "purahOnRailBarTapWithContext"
    public static let onMount = "purahOnMount"
    public static let onUnmount = "purahOnUnmount"

    public static let steppedItems = "purahSteppedItemsJSON"
    public static let createSteppedRowAccessoryWithContext = "purahCreateSteppedRowAccessoryWithContext"
    public static let createSteppedDrawerContentWithContext = "purahCreateSteppedDrawerContentWithContext"
    public static let createOverviewDrawerContentWithContext = "purahCreateOverviewDrawerContentWithContext"
    public static let decomposedPolicy = "purahDecomposedPolicyJSON"

    public static let dynamicBarColor = "purahDynamicBarColorHex"
    public static let dynamicAccentColor = "purahDynamicAccentColorHex"
    public static let activityState = "purahActivityState"
    public static let contextMenuItems = "purahContextMenuItemsJSON"
    public static let onContextMenuAction = "purahOnContextMenuAction"
    public static let acknowledgeAllAlerts = "purahAcknowledgeAllAlerts"
    public static let onPollingTick = "purahOnPollingTick"
    public static let handleAIResponse = "purahHandleAIResponse"
    public static let getAIContext = "purahGetAIContext"
    public static let getAIActions = "purahGetAIActions"
    public static let executeAIAction = "purahExecuteAIAction"
    public static let handoffTargets = "purahHandoffTargetsJSON"
    public static let receiveHandoff = "purahReceiveHandoff"

    public static let renderDeclarativeTreeJSON = "purahRenderDeclarativeTreeJSON"
    public static let renderDrawerJSON = "purahRenderDrawerJSON"
    public static let onDeclarativeAction = "purahOnDeclarativeAction"

    public static let all: [Descriptor] = [
        .init(name: manifest, requirement: .required, exampleExports: true),
        .init(name: version, requirement: .required, exampleExports: true),
        .init(name: hostActionBridge, requirement: .recommended, exampleExports: false),
        .init(name: createDrawerViewWithContext, requirement: .required, exampleExports: true),
        .init(name: updateContext, requirement: .recommended, exampleExports: true),
        .init(name: railBarState, requirement: .recommended, exampleExports: true),
        .init(name: headerAccessory, requirement: .optional, exampleExports: true),
        .init(name: headerTrailingItems, requirement: .optional, exampleExports: true),
        .init(name: onHeaderAction, requirement: .optional, exampleExports: true),
        .init(name: settingsSchema, requirement: .recommended, exampleExports: false),
        .init(name: onSettingChanged, requirement: .recommended, exampleExports: false),
        .init(name: createSettingsViewWithContext, requirement: .optional, exampleExports: true),
        .init(name: steppedItems, requirement: .optional, exampleExports: true),
        .init(name: decomposedPolicy, requirement: .optional, exampleExports: true),
        .init(name: createSteppedRowAccessoryWithContext, requirement: .optional, exampleExports: true),
        .init(name: createSteppedDrawerContentWithContext, requirement: .optional, exampleExports: true),
        .init(name: createOverviewDrawerContentWithContext, requirement: .optional, exampleExports: true),
        .init(name: onRailBarTapWithContext, requirement: .optional, exampleExports: true),
        .init(name: onMount, requirement: .optional, exampleExports: true),
        .init(name: onUnmount, requirement: .optional, exampleExports: true),
        .init(name: dynamicBarColor, requirement: .optional, exampleExports: true),
        .init(name: dynamicAccentColor, requirement: .optional, exampleExports: true),
        .init(name: activityState, requirement: .optional, exampleExports: false),
        .init(name: contextMenuItems, requirement: .optional, exampleExports: false),
        .init(name: onContextMenuAction, requirement: .optional, exampleExports: false),
        .init(name: acknowledgeAllAlerts, requirement: .optional, exampleExports: false),
        .init(name: onPollingTick, requirement: .optional, exampleExports: true),
        .init(name: handleAIResponse, requirement: .optional, exampleExports: false),
        .init(name: getAIContext, requirement: .optional, exampleExports: false),
        .init(name: getAIActions, requirement: .optional, exampleExports: false),
        .init(name: executeAIAction, requirement: .optional, exampleExports: false),
        .init(name: handoffTargets, requirement: .optional, exampleExports: true),
        .init(name: receiveHandoff, requirement: .optional, exampleExports: true),
        .init(name: renderDeclarativeTreeJSON, requirement: .optional, exampleExports: false),
        .init(name: renderDrawerJSON, requirement: .optional, exampleExports: false),
        .init(name: onDeclarativeAction, requirement: .optional, exampleExports: false)
    ]
}

// MARK: - Out-of-Process Declarative C-ABI Function Signatures

/// `(contextJSON, surface, subItemId?) -> declarativeTreeJSON?`
public typealias PurahABIRenderDeclarativeTreeFn = @convention(c) (
    UnsafePointer<CChar>,
    UnsafePointer<CChar>,
    UnsafePointer<CChar>?
) -> UnsafePointer<CChar>?

/// `(contextJSON) -> declarativeDrawerJSON?`
public typealias PurahABIRenderDrawerJSONFn = @convention(c) (
    UnsafePointer<CChar>
) -> UnsafePointer<CChar>?

/// `(contextJSON, actionId, payloadJSON) -> Void`
public typealias PurahABIOnDeclarativeActionFn = @convention(c) (
    UnsafePointer<CChar>,
    UnsafePointer<CChar>,
    UnsafePointer<CChar>
) -> Void

/// Wire representation of a pod's live activity state (`purahActivityState`).
public enum PurahABIActivityState: String, Codable, Sendable, Equatable {
    case idle
    case working

    public var podActivity: PurahPodActivity {
        switch self {
        case .idle: return .idle
        case .working: return .working
        }
    }

    public static func decode(_ raw: String) -> PurahABIActivityState? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            .lowercased()
        return PurahABIActivityState(rawValue: cleaned)
    }
}

/// Wire representation of a themed context menu item shared by
/// `purahContextMenuItemsJSON` and the `"showContextMenu"` host bridge action.
public struct PurahABIMenuItem: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var systemImage: String?
    public var isDestructive: Bool?
    public var isSeparator: Bool?

    public init(
        id: String,
        title: String = "",
        systemImage: String? = nil,
        isDestructive: Bool? = nil,
        isSeparator: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.isSeparator = isSeparator
    }

    enum CodingKeys: String, CodingKey {
        case id, title, systemImage, isDestructive, isSeparator
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        systemImage = try c.decodeIfPresent(String.self, forKey: .systemImage)
        isDestructive = try c.decodeIfPresent(Bool.self, forKey: .isDestructive)
        isSeparator = try c.decodeIfPresent(Bool.self, forKey: .isSeparator)
    }

    public static func decodeList(_ json: String) -> [PurahABIMenuItem] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([PurahABIMenuItem].self, from: data) else {
            return []
        }
        return decoded
    }
}

/// Optional JSON payload for `"setAlert"` and `"clearAlert"` bridge actions.
public struct PurahABIAlertPayload: Codable, Sendable, Equatable {
    public var id: String?
    public var title: String?
    public var message: String?

    public init(id: String? = nil, title: String? = nil, message: String? = nil) {
        self.id = id
        self.title = title
        self.message = message
    }

    public var composedMessage: String? {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (trimmedTitle?.isEmpty == false ? trimmedTitle : nil,
                trimmedMessage?.isEmpty == false ? trimmedMessage : nil) {
        case let (t?, m?):
            return "\(t): \(m)"
        case let (nil, m?):
            return m
        case let (t?, nil):
            return t
        case (nil, nil):
            return nil
        }
    }

    public static func decode(_ raw: String?) -> PurahABIAlertPayload? {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PurahABIAlertPayload.self, from: data)
    }
}

/// JSON payload for the `"showContextMenu"` host bridge action.
public struct PurahABIShowContextMenuRequest: Codable, Sendable, Equatable {
    public var items: [PurahABIMenuItem]
    public var x: Double?
    public var y: Double?

    public init(items: [PurahABIMenuItem], x: Double? = nil, y: Double? = nil) {
        self.items = items
        self.x = x
        self.y = y
    }
}

/// JSON payload for the `"setHardwareControl"` host bridge action (gated by `.hardwareControl`).
public struct PurahABIHardwareControlRequest: Codable, Sendable, Equatable {
    public var chargeMode: SMCChargeControlMode?
    public var fanMode: SMCFanControlMode?
    public var restoreAllDefaults: Bool?

    public init(
        chargeMode: SMCChargeControlMode? = nil,
        fanMode: SMCFanControlMode? = nil,
        restoreAllDefaults: Bool? = nil
    ) {
        self.chargeMode = chargeMode
        self.fanMode = fanMode
        self.restoreAllDefaults = restoreAllDefaults
    }

    public static func decode(_ raw: String?) -> PurahABIHardwareControlRequest? {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PurahABIHardwareControlRequest.self, from: data)
    }
}
