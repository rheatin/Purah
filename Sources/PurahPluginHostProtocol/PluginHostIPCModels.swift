// Sources/PurahPluginHostProtocol/PluginHostIPCModels.swift
import Foundation

/// Host bridge action emitted by a plugin running inside `PurahPluginHost` and
/// flushed back to `Purah.app` inside the IPC response envelope.
public struct PluginHostBridgeAction: Codable, Sendable, Equatable {
    public let pluginId: String
    public let action: String
    public let payload: String?

    public init(pluginId: String, action: String, payload: String? = nil) {
        self.pluginId = pluginId
        self.action = action
        self.payload = payload
    }
}

/// Batched snapshot of all non-view C-ABI state queries returned in a single
/// IPC round-trip by `PurahPluginHost`.
public struct PluginHostStateSnapshot: Codable, Equatable, Sendable {
    public var railBarStateJSON: String?
    public var headerAccessoryJSON: String?
    public var headerTrailingItemsJSON: String?
    public var steppedItemsJSON: String?
    public var decomposedPolicyJSON: String?
    public var settingsSchemaJSON: String?
    public var dynamicBarColorHex: String?
    public var dynamicAccentColorHex: String?
    /// Live activity state: `0` = idle, `1` = working.
    public var activityState: Int32?
    public var contextMenuItemsJSON: String?
    public var aiActionsJSON: String?
    public var handoffTargetsJSON: String?

    public init(
        railBarStateJSON: String? = nil,
        headerAccessoryJSON: String? = nil,
        headerTrailingItemsJSON: String? = nil,
        steppedItemsJSON: String? = nil,
        decomposedPolicyJSON: String? = nil,
        settingsSchemaJSON: String? = nil,
        dynamicBarColorHex: String? = nil,
        dynamicAccentColorHex: String? = nil,
        activityState: Int32? = nil,
        contextMenuItemsJSON: String? = nil,
        aiActionsJSON: String? = nil,
        handoffTargetsJSON: String? = nil
    ) {
        self.railBarStateJSON = railBarStateJSON
        self.headerAccessoryJSON = headerAccessoryJSON
        self.headerTrailingItemsJSON = headerTrailingItemsJSON
        self.steppedItemsJSON = steppedItemsJSON
        self.decomposedPolicyJSON = decomposedPolicyJSON
        self.settingsSchemaJSON = settingsSchemaJSON
        self.dynamicBarColorHex = dynamicBarColorHex
        self.dynamicAccentColorHex = dynamicAccentColorHex
        self.activityState = activityState
        self.contextMenuItemsJSON = contextMenuItemsJSON
        self.aiActionsJSON = aiActionsJSON
        self.handoffTargetsJSON = handoffTargetsJSON
    }
}

/// Request commands spoken over the private length-prefixed JSON pipe between
/// `Purah.app` and an isolated `PurahPluginHost` child process.
public enum PluginHostCommand: Codable, Sendable, Equatable {
    case ping
    case loadDylib(path: String)
    case getManifest
    case renderDeclarativeTree(surface: String, subItemId: String?, contextJSON: String)
    case handleAction(actionId: String, payloadJSON: String?, contextJSON: String)
    case tick(contextJSON: String)
    case getAIContext(contextJSON: String)
    case executeAIAction(actionId: String, parameters: [String: String], contextJSON: String)
    case shutdown
    case getStateSnapshot(contextJSON: String)
    case setSetting(key: String, value: String)
    case headerAction(actionId: String, contextJSON: String)
    case contextMenuAction(actionId: String, contextJSON: String)
    case railBarTap(subItemId: String?, contextJSON: String)
    case acknowledgeAlerts
    case deliverAIResponse(requestId: String, answer: String?, error: String?)
    case receiveHandoff(payloadJSON: String, contextJSON: String)
}

/// Framed IPC request envelope carrying a monotonic correlation ID.
public struct PluginHostRequestEnvelope: Codable, Sendable, Equatable {
    public let id: UInt64
    public let command: PluginHostCommand

    public init(id: UInt64, command: PluginHostCommand) {
        self.id = id
        self.command = command
    }
}

/// Result payload returned by `PurahPluginHost` for a single request.
public enum PluginHostResponseResult: Codable, Sendable, Equatable {
    case ok(payloadJSON: String?)
    case error(code: String, message: String)
}

/// Framed IPC response envelope correlated by request `id`.
public struct PluginHostResponseEnvelope: Codable, Sendable, Equatable {
    public let id: UInt64
    public let result: PluginHostResponseResult
    public let hostActions: [PluginHostBridgeAction]?

    public init(
        id: UInt64,
        result: PluginHostResponseResult,
        hostActions: [PluginHostBridgeAction]? = nil
    ) {
        self.id = id
        self.result = result
        self.hostActions = hostActions
    }
}
