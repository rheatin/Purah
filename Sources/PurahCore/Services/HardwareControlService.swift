// Sources/PurahCore/Services/HardwareControlService.swift
import Foundation
import AppKit
import Observation
import ServiceManagement
@preconcurrency import XPC

public enum SMCDaemonRegistrationStatus: Sendable, Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound

    public var accessStatus: AccessStatus {
        switch self {
        case .enabled:
            return .authorized
        case .notRegistered, .notFound:
            return .notDetermined
        case .requiresApproval:
            return .denied
        }
    }

    static func from(_ status: SMAppService.Status) -> SMCDaemonRegistrationStatus {
        switch status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .notRegistered
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notRegistered
        }
    }
}

public struct SMCDaemonController: Sendable {
    public var status: @Sendable () -> SMCDaemonRegistrationStatus
    public var register: @Sendable () throws -> Void
    public var unregister: @Sendable () async throws -> Void
    public var openLoginItemsSettings: @Sendable () -> Void

    public init(
        status: @escaping @Sendable () -> SMCDaemonRegistrationStatus,
        register: @escaping @Sendable () throws -> Void,
        unregister: @escaping @Sendable () async throws -> Void,
        openLoginItemsSettings: @escaping @Sendable () -> Void = {}
    ) {
        self.status = status
        self.register = register
        self.unregister = unregister
        self.openLoginItemsSettings = openLoginItemsSettings
    }

    public static var live: SMCDaemonController {
        SMCDaemonController(
            status: {
                let service = SMAppService.daemon(plistName: SMCHelperConstants.plistName)
                return SMCDaemonRegistrationStatus.from(service.status)
            },
            register: {
                let service = SMAppService.daemon(plistName: SMCHelperConstants.plistName)
                try service.register()
            },
            unregister: {
                let service = SMAppService.daemon(plistName: SMCHelperConstants.plistName)
                try await service.unregister()
            },
            openLoginItemsSettings: {
                DispatchQueue.main.async {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        )
    }
}

public struct SMCHelperXPCTransport: Sendable {
    public var send: @Sendable (SMCHelperCommand) async -> SMCHelperStatus?
    public var disconnect: @Sendable () -> Void

    public init(
        send: @escaping @Sendable (SMCHelperCommand) async -> SMCHelperStatus?,
        disconnect: @escaping @Sendable () -> Void = {}
    ) {
        self.send = send
        self.disconnect = disconnect
    }

    public static func live() -> SMCHelperXPCTransport {
        let client = LiveSMCHelperXPCClient()
        return SMCHelperXPCTransport(
            send: { command in
                await client.send(command)
            },
            disconnect: {
                client.disconnect()
            }
        )
    }
}

private final class LiveSMCHelperXPCClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.rheatin.purah.smc-helper.xpc-client")
    private var connection: xpc_connection_t?

    private func ensureConnection() -> xpc_connection_t {
        if let existing = connection {
            return existing
        }
        let conn = xpc_connection_create_mach_service(
            SMCHelperConstants.machServiceName,
            queue,
            UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED)
        )
        xpc_connection_set_event_handler(conn) { [weak self] event in
            if xpc_get_type(event) == XPC_TYPE_ERROR {
                self?.connection = nil
            }
        }
        xpc_connection_resume(conn)
        connection = conn
        return conn
    }

    func send(_ command: SMCHelperCommand) async -> SMCHelperStatus? {
        guard let encoded = try? JSONEncoder().encode(command) else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                let conn = self.ensureConnection()
                let message = xpc_dictionary_create(nil, nil, 0)
                encoded.withUnsafeBytes { rawBuffer in
                    if let base = rawBuffer.baseAddress {
                        xpc_dictionary_set_data(message, "payload", base, rawBuffer.count)
                    }
                }
                xpc_connection_send_message_with_reply(conn, message, self.queue) { reply in
                    if xpc_get_type(reply) == XPC_TYPE_ERROR {
                        self.connection = nil
                        continuation.resume(returning: nil)
                        return
                    }
                    var length: Int = 0
                    guard let bytes = xpc_dictionary_get_data(reply, "payload", &length), length > 0 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let data = Data(bytes: bytes, count: length)
                    let decoded = try? JSONDecoder().decode(SMCHelperStatus.self, from: data)
                    continuation.resume(returning: decoded)
                }
            }
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            if let conn = self?.connection {
                xpc_connection_cancel(conn)
            }
            self?.connection = nil
        }
    }
}

@Observable
@MainActor
public final class HardwareControlService {
    public static let shared = HardwareControlService()

    public private(set) var registrationStatus: SMCDaemonRegistrationStatus = .notRegistered
    public private(set) var status: SMCHelperStatus = SMCHelperStatus()

    private let daemonController: SMCDaemonController
    private let transport: SMCHelperXPCTransport
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?

    public var accessStatus: AccessStatus {
        registrationStatus.accessStatus
    }

    public init(
        daemonController: SMCDaemonController = .live,
        transport: SMCHelperXPCTransport = .live()
    ) {
        self.daemonController = daemonController
        self.transport = transport
        self.registrationStatus = daemonController.status()
    }

    @discardableResult
    public func refreshRegistrationStatus() -> AccessStatus {
        let current = daemonController.status()
        registrationStatus = current
        if current != .enabled {
            stopHeartbeat()
            status.isConnected = false
            status.chargeMode = .systemDefault
            status.fanMode = .auto
        }
        return current.accessStatus
    }

    public func requestEnableHelper() async -> AccessStatus {
        let before = daemonController.status()
        registrationStatus = before
        if before == .enabled {
            _ = await refreshHelperStatus()
            return .authorized
        }
        if before == .requiresApproval {
            daemonController.openLoginItemsSettings()
            return .denied
        }

        do {
            try daemonController.register()
        } catch {
            status.lastError = error.localizedDescription
        }

        let after = daemonController.status()
        registrationStatus = after
        switch after {
        case .enabled:
            _ = await refreshHelperStatus()
            return .authorized
        case .requiresApproval:
            daemonController.openLoginItemsSettings()
            return .denied
        case .notRegistered, .notFound:
            return .notDetermined
        }
    }

    @discardableResult
    public func uninstallHelper() async -> Bool {
        stopHeartbeat()
        if registrationStatus == .enabled {
            _ = await transport.send(.restoreAllDefaults)
        }
        transport.disconnect()
        do {
            try await daemonController.unregister()
        } catch {
            status.lastError = error.localizedDescription
            _ = refreshRegistrationStatus()
            return false
        }
        registrationStatus = daemonController.status()
        status = SMCHelperStatus()
        return registrationStatus != .enabled
    }

    @discardableResult
    public func refreshHelperStatus() async -> SMCHelperStatus {
        guard refreshRegistrationStatus() == .authorized else {
            return status
        }
        return await send(.ping)
    }

    @discardableResult
    public func setChargeMode(_ mode: SMCChargeControlMode) async -> SMCHelperStatus {
        guard refreshRegistrationStatus() == .authorized else {
            status.lastError = "Hardware Control helper is not authorized."
            return status
        }
        let normalized = mode.clamped
        let reply = await send(.setChargeMode(normalized))
        updateHeartbeatLifecycle()
        return reply
    }

    @discardableResult
    public func setFanMode(_ mode: SMCFanControlMode) async -> SMCHelperStatus {
        guard refreshRegistrationStatus() == .authorized else {
            status.lastError = "Hardware Control helper is not authorized."
            return status
        }
        let reply = await send(.setFanMode(mode))
        updateHeartbeatLifecycle()
        return reply
    }

    @discardableResult
    public func restoreAllDefaults() async -> SMCHelperStatus {
        stopHeartbeat()
        guard refreshRegistrationStatus() == .authorized else {
            status = SMCHelperStatus()
            return status
        }
        return await send(.restoreAllDefaults)
    }

    private func send(_ command: SMCHelperCommand) async -> SMCHelperStatus {
        if let reply = await transport.send(command) {
            status = reply
            return reply
        }
        status.isConnected = false
        status.lastError = "Unable to reach PurahSMCHelper daemon."
        return status
    }

    private func updateHeartbeatLifecycle() {
        let needsHeartbeat = registrationStatus == .enabled
            && (status.fanMode.isManualActive || status.chargeMode.isCustomActive)
        if needsHeartbeat {
            startHeartbeatIfNeeded()
        } else {
            stopHeartbeat()
        }
    }

    private func startHeartbeatIfNeeded() {
        guard heartbeatTask == nil else { return }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { break }
                guard self.registrationStatus == .enabled else { break }
                _ = await self.send(.ping)
                if !self.status.fanMode.isManualActive && !self.status.chargeMode.isCustomActive {
                    break
                }
            }
            self?.heartbeatTask = nil
        }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }
}
