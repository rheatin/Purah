// Sources/PurahUI/Permissions/PermissionInventory.swift
import PurahCore

/// One permission, and the plugins whose manifests declare it.
public struct PermissionGroup: Identifiable, Sendable {
    public let permission: PluginPermission
    public let manifests: [PurahPluginManifest]

    public var id: String { permission.rawValue }

    public init(permission: PluginPermission, manifests: [PurahPluginManifest]) {
        self.permission = permission
        self.manifests = manifests
    }

    /// `Calendar, Todo` — for the one-line "requested by" note.
    public var pluginNames: String {
        manifests.map(\.displayName).joined(separator: ", ")
    }
}

/// The single answer to "which permissions does this copy of Purah actually
/// need?". The settings matrix and the onboarding panel both read it, so a
/// plugin that declares a capability shows up in both without a second list to
/// keep in sync — and a permission no installed plugin declares never appears.
@MainActor
public enum PermissionInventory {

    /// Grouped permissions, TCC-restricted ones first, then by name.
    public static func groups(
        manifests: [PurahPluginManifest] = PluginRegistry.shared.allCatalogPlugins.map(\.manifest)
    ) -> [PermissionGroup] {
        var declared: [PluginPermission: [PurahPluginManifest]] = [:]
        for manifest in manifests {
            for permission in manifest.permissions {
                declared[permission, default: []].append(manifest)
            }
        }
        return PluginPermission.allCases
            .sorted { a, b in
                if a.isTCCRestricted != b.isTCCRestricted { return a.isTCCRestricted }
                return a.rawValue < b.rawValue
            }
            .compactMap { permission in
                guard let group = declared[permission], !group.isEmpty else { return nil }
                return PermissionGroup(permission: permission, manifests: group)
            }
    }

    /// Groups where granting means something the person can do right here.
    ///
    /// `fileSystem` is TCC-restricted but has no prompt — its status is always
    /// `standardCapability` — so offering a button for it would be a row that
    /// never needs a click. Everything else with a privacy anchor does prompt.
    ///
    /// Read-only: callers refresh `PermissionManager` themselves, because a
    /// status refresh inside a view body would write state during render.
    public static func promptable() -> [PermissionGroup] {
        let permissions = PermissionManager.shared
        return groups().filter {
            $0.permission != .hardwareControl
                && $0.permission.privacySettingsAnchor != nil
                && permissions.status(for: $0.permission) != .standardCapability
        }
    }
}

/// Snapshot of macOS privacy & background-service readiness across all
/// permissions declared by installed plugins.
public struct PermissionAuditSummary: Sendable, Equatable {
    public let promptableTotal: Int
    public let grantedCount: Int
    public let pendingCount: Int
    public let attentionCount: Int
    public let hasDirectPromptPending: Bool
    public let backgroundServiceStatus: AccessStatus?

    public var allPrivacyGranted: Bool {
        promptableTotal > 0 && grantedCount == promptableTotal
    }

    public var progress: Double {
        guard promptableTotal > 0 else { return 1.0 }
        return Double(grantedCount) / Double(promptableTotal)
    }

    public var needsAttention: Bool {
        attentionCount > 0 || backgroundServiceStatus == .requiresApproval || backgroundServiceStatus == .denied
    }

    public static func evaluate(
        groups: [PermissionGroup],
        statusFor: (PluginPermission) -> AccessStatus
    ) -> PermissionAuditSummary {
        var promptableTotal = 0
        var grantedCount = 0
        var pendingCount = 0
        var attentionCount = 0
        var hasDirectPromptPending = false
        var backgroundServiceStatus: AccessStatus?

        for group in groups {
            let permission = group.permission
            let status = statusFor(permission)

            if permission.isBackgroundHelperService {
                backgroundServiceStatus = status
                continue
            }

            guard permission.isTCCRestricted,
                  permission.privacySettingsAnchor != nil,
                  status != .standardCapability else {
                continue
            }

            promptableTotal += 1
            switch status {
            case .authorized:
                grantedCount += 1
            case .notDetermined:
                pendingCount += 1
                if permission == .calendar || permission == .reminders || permission == .microphone {
                    hasDirectPromptPending = true
                }
            case .denied, .restricted, .requiresApproval:
                attentionCount += 1
            case .standardCapability:
                break
            }
        }

        return PermissionAuditSummary(
            promptableTotal: promptableTotal,
            grantedCount: grantedCount,
            pendingCount: pendingCount,
            attentionCount: attentionCount,
            hasDirectPromptPending: hasDirectPromptPending,
            backgroundServiceStatus: backgroundServiceStatus
        )
    }
}

/// Lightweight badge summary for the Preferences sidebar Permissions tab.
///
/// Scopes to currently enabled pods so users are never nagged about permissions
/// belonging to disabled pods, and keeps opt-in `hardwareControl` quiet unless
/// macOS explicitly requires Login Items approval or denied it.
public struct PermissionsRailBadge: Sendable, Equatable {
    public enum Severity: Sendable, Equatable {
        case none
        case pending
        case attention
    }

    public let count: Int
    public let severity: Severity

    public static func evaluate(
        groups: [PermissionGroup],
        enabledPodIds: Set<String>?,
        statusFor: (PluginPermission) -> AccessStatus
    ) -> PermissionsRailBadge {
        var attention = 0
        var pending = 0

        for group in groups {
            if let enabledPodIds {
                let usedByEnabledPod = group.manifests.contains { enabledPodIds.contains($0.id) }
                guard usedByEnabledPod else { continue }
            }

            let permission = group.permission
            let status = statusFor(permission)

            if permission.isBackgroundHelperService {
                if status == .requiresApproval || status == .denied {
                    attention += 1
                }
                continue
            }

            guard permission.isTCCRestricted,
                  permission.privacySettingsAnchor != nil,
                  status != .standardCapability else {
                continue
            }

            switch status {
            case .denied, .restricted, .requiresApproval:
                attention += 1
            case .notDetermined:
                pending += 1
            case .authorized, .standardCapability:
                break
            }
        }

        let total = attention + pending
        if attention > 0 {
            return PermissionsRailBadge(count: total, severity: .attention)
        } else if pending > 0 {
            return PermissionsRailBadge(count: total, severity: .pending)
        } else {
            return PermissionsRailBadge(count: 0, severity: .none)
        }
    }
}

/// Per-permission macOS setup & recovery guidance so users never hit a dead-end
/// when TCC requires toggling an entry in System Settings.
@MainActor
public enum PermissionGuidance {
    public static func setupHint(for permission: PluginPermission, status: AccessStatus) -> String? {
        switch permission {
        case .hardwareControl:
            guard status == .requiresApproval else { return nil }
            return "permissions.hardwareControl.loginItemsHint".localized
        case .calendar:
            guard status == .denied || status == .restricted else { return nil }
            return SettingsUXCopy.text(
                "permissions.guidance.calendar",
                "Set Purah to Full Access in System Settings → Privacy & Security → Calendars. “Add Events Only” cannot read your timeline."
            )
        case .reminders:
            guard status == .denied || status == .restricted else { return nil }
            return SettingsUXCopy.text(
                "permissions.guidance.reminders",
                "Enable Purah in System Settings → Privacy & Security → Reminders so tasks stay synced."
            )
        case .microphone:
            guard status == .denied || status == .restricted else { return nil }
            return SettingsUXCopy.text(
                "permissions.guidance.microphone",
                "Enable Purah in System Settings → Privacy & Security → Microphone to allow voice capture."
            )
        case .accessibility:
            guard status == .notDetermined || status == .denied || status == .restricted else { return nil }
            return SettingsUXCopy.text(
                "permissions.guidance.accessibility",
                "Toggle Purah on in System Settings → Privacy & Security → Accessibility. macOS applies trust immediately once enabled."
            )
        case .screenRecording:
            guard status == .notDetermined || status == .denied || status == .restricted else { return nil }
            return SettingsUXCopy.text(
                "permissions.guidance.screenRecording",
                "Toggle Purah on in System Settings → Privacy & Security → Screen & System Audio Recording. You may need to quit and reopen Purah after enabling."
            )
        case .appleMusic, .shellExecution, .machTelemetry, .fileSystem, .pasteboard:
            return nil
        }
    }

    public static func localizedName(for permission: PluginPermission) -> String {
        switch permission {
        case .calendar:
            return SettingsUXCopy.text("permissions.name.calendar", permission.rawValue)
        case .reminders:
            return SettingsUXCopy.text("permissions.name.reminders", permission.rawValue)
        case .microphone:
            return SettingsUXCopy.text("permissions.name.microphone", permission.rawValue)
        case .appleMusic:
            return SettingsUXCopy.text("permissions.name.appleMusic", permission.rawValue)
        case .shellExecution:
            return SettingsUXCopy.text("permissions.name.shellExecution", permission.rawValue)
        case .machTelemetry:
            return SettingsUXCopy.text("permissions.name.machTelemetry", permission.rawValue)
        case .hardwareControl:
            return SettingsUXCopy.text("permissions.name.hardwareControl", permission.rawValue)
        case .fileSystem:
            return SettingsUXCopy.text("permissions.name.fileSystem", permission.rawValue)
        case .pasteboard:
            return SettingsUXCopy.text("permissions.name.pasteboard", permission.rawValue)
        case .accessibility:
            return SettingsUXCopy.text("permissions.name.accessibility", permission.rawValue)
        case .screenRecording:
            return SettingsUXCopy.text("permissions.name.screenRecording", permission.rawValue)
        }
    }
}
