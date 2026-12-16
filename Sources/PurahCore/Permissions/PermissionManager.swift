// Sources/PurahCore/Permissions/PermissionManager.swift
import Foundation
// EventKit's headers predate Swift concurrency: `EKEventStore` is neither
// `Sendable` nor main-actor isolated, and its `request…` methods are imported
// as non-isolated `async`, so a Swift 6 compiler reads `await
// eventStore.requestFullAccessToEvents()` from `@MainActor` code as sending a
// non-Sendable value across an isolation boundary. `@preconcurrency` states
// what is actually true — the class is only used from the main actor — instead
// of silencing the diagnostic at the call site.
@preconcurrency import EventKit
import AVFoundation
import AppKit
import ApplicationServices
import CoreGraphics
import Observation
import ServiceManagement

public enum AccessStatus: String, Codable, Sendable, CaseIterable {
    case authorized
    case notDetermined
    case requiresApproval
    case denied
    case restricted
    case standardCapability

    @MainActor
    public var title: String {
        switch self {
        case .authorized: return "permissions.status.authorized".localized
        case .notDetermined: return "permissions.status.notDetermined".localized
        case .requiresApproval: return "permissions.status.requiresApproval".localized
        case .denied: return "permissions.status.denied".localized
        case .restricted: return "permissions.status.restricted".localized
        case .standardCapability: return "permissions.status.standardCapability".localized
        }
    }

    public var isGranted: Bool {
        self == .authorized || self == .standardCapability
    }
}

@Observable
@MainActor
public final class PermissionManager {
    public static let shared = PermissionManager()

    public private(set) var calendarStatus: AccessStatus = .notDetermined
    public private(set) var remindersStatus: AccessStatus = .notDetermined
    public private(set) var musicStatus: AccessStatus = .standardCapability
    public private(set) var microphoneStatus: AccessStatus = .notDetermined
    public private(set) var hardwareControlStatus: AccessStatus = .notDetermined
    public private(set) var accessibilityStatus: AccessStatus = .notDetermined
    public private(set) var screenRecordingStatus: AccessStatus = .notDetermined

    private var eventStore = EKEventStore()
    private let notificationCenter: NotificationCenter
    @ObservationIgnored private nonisolated(unsafe) var observerTokens: [NSObjectProtocol] = []
    private let calendarAuthorizationReader: @MainActor () -> EKAuthorizationStatus
    private let remindersAuthorizationReader: @MainActor () -> EKAuthorizationStatus
    private let hardwareControlStatusReader: @MainActor () -> AccessStatus
    private let hardwareControlRequester: @MainActor () async -> Bool
    private let accessibilityTrustedReader: @MainActor () -> Bool
    private let accessibilityRequester: @MainActor () -> Bool
    private let screenRecordingPreflightReader: @MainActor () -> Bool
    private let screenRecordingRequester: @MainActor () -> Bool

    public init(
        notificationCenter: NotificationCenter = .default,
        calendarAuthorizationReader: @escaping @MainActor () -> EKAuthorizationStatus = {
            EKEventStore.authorizationStatus(for: .event)
        },
        remindersAuthorizationReader: @escaping @MainActor () -> EKAuthorizationStatus = {
            EKEventStore.authorizationStatus(for: .reminder)
        },
        hardwareControlStatusReader: @escaping @MainActor () -> AccessStatus = {
            HardwareControlService.shared.refreshRegistrationStatus()
        },
        hardwareControlRequester: @escaping @MainActor () async -> Bool = {
            await HardwareControlService.shared.requestEnableHelper() == .authorized
        },
        accessibilityTrustedReader: @escaping @MainActor () -> Bool = {
            AXIsProcessTrusted()
        },
        accessibilityRequester: @escaping @MainActor () -> Bool = {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        },
        screenRecordingPreflightReader: @escaping @MainActor () -> Bool = {
            CGPreflightScreenCaptureAccess()
        },
        screenRecordingRequester: @escaping @MainActor () -> Bool = {
            CGRequestScreenCaptureAccess()
        }
    ) {
        self.notificationCenter = notificationCenter
        self.calendarAuthorizationReader = calendarAuthorizationReader
        self.remindersAuthorizationReader = remindersAuthorizationReader
        self.hardwareControlStatusReader = hardwareControlStatusReader
        self.hardwareControlRequester = hardwareControlRequester
        self.accessibilityTrustedReader = accessibilityTrustedReader
        self.accessibilityRequester = accessibilityRequester
        self.screenRecordingPreflightReader = screenRecordingPreflightReader
        self.screenRecordingRequester = screenRecordingRequester
        refreshStatuses()
        registerAuthorizationObservers()
    }

    deinit {
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
    }

    private func registerAuthorizationObservers() {
        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.refreshStatuses()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.refreshStatuses()
                }
            }
        }

        let observedNames: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            .EKEventStoreChanged
        ]

        observerTokens = observedNames.map { name in
            notificationCenter.addObserver(forName: name, object: nil, queue: nil, using: handler)
        }
    }

    public func refreshStatuses() {
        eventStore.reset()
        let calEKStatus = calendarAuthorizationReader()
        self.calendarStatus = Self.status(from: calEKStatus)

        let remEKStatus = remindersAuthorizationReader()
        self.remindersStatus = Self.status(from: remEKStatus)

        // Apple Music observes standard distributed notifications without TCC prompt
        self.musicStatus = .standardCapability

        self.microphoneStatus = Self.status(fromCaptureAuthorization:
            AVCaptureDevice.authorizationStatus(for: .audio))

        self.hardwareControlStatus = hardwareControlStatusReader()
        self.accessibilityStatus = accessibilityTrustedReader() ? .authorized : .notDetermined
        self.screenRecordingStatus = screenRecordingPreflightReader() ? .authorized : .notDetermined
    }

    public func status(for permission: PluginPermission) -> AccessStatus {
        switch permission {
        case .calendar: return calendarStatus
        case .reminders: return remindersStatus
        case .microphone: return microphoneStatus
        case .hardwareControl: return hardwareControlStatus
        case .accessibility: return accessibilityStatus
        case .screenRecording: return screenRecordingStatus
        case .appleMusic, .pasteboard, .machTelemetry, .shellExecution, .fileSystem:
            return .standardCapability
        }
    }

    /// Exhaustive on purpose: a `default: return true` here silently granted
    /// every capability added later, so a new TCC-gated permission would have
    /// looked authorized and never prompted. Adding a case now fails to
    /// compile until someone decides what it means.
    public func requestAccess(for permission: PluginPermission) async -> Bool {
        switch permission {
        case .calendar: return await requestCalendarAccess()
        case .reminders: return await requestRemindersAccess()
        case .microphone: return await requestMicrophoneAccess()
        case .hardwareControl: return await requestHardwareControlAccess()
        case .accessibility: return requestAccessibilityAccess()
        case .screenRecording: return requestScreenRecordingAccess()
        case .appleMusic, .pasteboard, .machTelemetry, .shellExecution, .fileSystem:
            return true
        }
    }

    public static func status(fromCaptureAuthorization status: AVAuthorizationStatus) -> AccessStatus {
        switch status {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .notDetermined
        }
    }

    public static func status(from ekStatus: EKAuthorizationStatus) -> AccessStatus {
        switch ekStatus {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        // Purah's Calendar pod reads events and requires Full Access (`.fullAccess`).
        // `.writeOnly` ("Add Events Only" on macOS 14+) returns 0 calendars/events when
        // reading and must direct the user to grant Full Access in System Settings.
        case .writeOnly: .denied
        case .authorized, .fullAccess: .authorized
        @unknown default: .notDetermined
        }
    }

    public func requestCalendarAccess() async -> Bool {
        do {
            let granted: Bool
            if #available(macOS 14.0, *) {
                granted = try await eventStore.requestFullAccessToEvents()
            } else {
                granted = try await eventStore.requestAccess(to: .event)
            }
            refreshStatuses()
            SystemCalendarSyncService.shared.resetStore()
            return granted
        } catch {
            refreshStatuses()
            return false
        }
    }

    public func requestRemindersAccess() async -> Bool {
        do {
            let granted: Bool
            if #available(macOS 14.0, *) {
                granted = try await eventStore.requestFullAccessToReminders()
            } else {
                granted = try await eventStore.requestAccess(to: .reminder)
            }
            refreshStatuses()
            SystemRemindersSyncService.shared.resetStore()
            return granted
        } catch {
            refreshStatuses()
            return false
        }
    }

    /// The system prompt names Purah, because TCC keys on the app. That is why
    /// a plugin can only *ask the host* for this: a dylib that called
    /// `AVCaptureDevice.requestAccess` itself would still raise the same app
    /// sheet, and the host would have no chance to check the declaration first.
    public func requestMicrophoneAccess() async -> Bool {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refreshStatuses()
        return granted
    }

    /// Explicit opt-in only: never called during onboarding or `guaranteeAllAccess()`.
    public func requestHardwareControlAccess() async -> Bool {
        let granted = await hardwareControlRequester()
        refreshStatuses()
        return granted
    }

    /// Prompts macOS Accessibility permission via `AXIsProcessTrustedWithOptions`.
    @discardableResult
    public func requestAccessibilityAccess() -> Bool {
        let granted = accessibilityRequester()
        refreshStatuses()
        return granted
    }

    /// Prompts macOS Screen Recording permission via `CGRequestScreenCaptureAccess`.
    @discardableResult
    public func requestScreenRecordingAccess() -> Bool {
        let granted = screenRecordingRequester()
        refreshStatuses()
        return granted
    }

    public func openSystemSettings(for service: String = "Privacy_Calendars") {
        if service == "LoginItems" {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        let urlString = "x-apple.systempreferences:com.apple.preference.security?\(service)"
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    public func guaranteeAllAccess() async -> (calendar: Bool, reminders: Bool) {
        let cal = await requestCalendarAccess()
        let rem = await requestRemindersAccess()
        return (cal, rem)
    }

    // MARK: - Runtime Capability Enforcement & Sandboxing
    public func enforceCapability(pluginId: String, permission: PluginPermission, declaredIn permissions: [PluginPermission]) throws {
        guard permissions.contains(permission) else {
            throw PurahCapabilityError.permissionNotDeclared(pluginId: pluginId, permission: permission)
        }
        let stat = status(for: permission)
        guard stat.isGranted else {
            throw PurahCapabilityError.permissionNotAuthorized(pluginId: pluginId, permission: permission)
        }
    }
}

public enum PurahCapabilityError: Error, LocalizedError, Sendable, Equatable {
    case permissionNotDeclared(pluginId: String, permission: PluginPermission)
    case permissionNotAuthorized(pluginId: String, permission: PluginPermission)

    public var errorDescription: String? {
        switch self {
        case .permissionNotDeclared(let id, let perm):
            return "Plugin '\(id)' attempted to access capability '\(perm.rawValue)' without declaring it in manifest.permissions."
        case .permissionNotAuthorized(let id, let perm):
            return "Plugin '\(id)' requested capability '\(perm.rawValue)' which is not authorized by system policy."
        }
    }
}
