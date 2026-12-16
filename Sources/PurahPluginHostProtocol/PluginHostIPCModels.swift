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
