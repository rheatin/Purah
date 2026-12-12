// Sources/PurahUI/Permissions/SystemAccessSettingsView.swift
import SwiftUI
import PurahCore

public struct SystemAccessSettingsView: View {
    public let store: PurahWorkspaceStore
    private var permissions: PermissionManager {
        PermissionManager.shared
    }
    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(store: PurahWorkspaceStore) {
        self.store = store
    }

    /// Shared with the onboarding permission panel — see `PermissionInventory`.
    private var groupedPermissions: [PermissionGroup] {
        PermissionInventory.groups()
    }

    public var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 20) {
                header

                statusCard

                let privacyPermissions = groupedPermissions.filter {
                    $0.permission.isTCCRestricted && !$0.permission.isBackgroundHelperService
                }
                let backgroundServices = groupedPermissions.filter {
                    $0.permission.isBackgroundHelperService
                }
                let standardCapabilities = groupedPermissions.filter {
                    !$0.permission.isTCCRestricted
                }

                if !privacyPermissions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("permissions.tcc.title".localized, color: tokens.hudSecondaryInk)

                        ForEach(privacyPermissions, id: \.permission.rawValue) { item in
                            dynamicPermissionCard(permission: item.permission, manifests: item.manifests)
                        }
                    }
                }

                if !backgroundServices.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("permissions.backgroundService.title".localized, color: tokens.hudSecondaryInk)

                        ForEach(backgroundServices, id: \.permission.rawValue) { item in
                            dynamicPermissionCard(permission: item.permission, manifests: item.manifests)
                        }
                    }
                }

                if !standardCapabilities.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("permissions.ambient.title".localized, color: tokens.hudSecondaryInk)

                        ForEach(standardCapabilities, id: \.permission.rawValue) { item in
                            dynamicPermissionCard(permission: item.permission, manifests: item.manifests)
                        }
                    }
                }

                let unsupported = unsupportedDeclarations
                if !unsupported.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("permissions.unsupported.title".localized, color: tokens.warningAccent)

                        ForEach(unsupported, id: \.self) { line in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.warningAccent)
                                Text(line)
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.warningAccent)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(tokens.warningAccent.opacity(0.10))
                            .cornerRadius(6)
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 560)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundColor(tokens.hudSecondaryInk)
                        .font(.title2)
                    Text("permissions.matrix.title".localized)
                        .font(.title3.weight(.bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                }
                Text("permissions.matrix.subtitle".localized)
                    .font(.subheadline)
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                permissions.refreshStatuses()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .buttonStyle(.plain)
            .help("help.refreshPermissions".localized)
            .accessibilityLabel("help.refreshPermissions".localized)
        }
        .padding(.horizontal, 4)
    }

    private var statusCard: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("permissions.status.title".localized)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(tokens.hudPrimaryInk)
                Text(summaryText)
                    .font(.caption2)
                    .foregroundColor(tokens.hudSecondaryInk)
            }

            Spacer()

            Button {
                Task { @MainActor in
                    _ = await permissions.guaranteeAllAccess()
                    if PermissionInventory.promptable().contains(where: { $0.permission == .microphone }),
                       permissions.status(for: .microphone) == .notDetermined {
                        _ = await permissions.requestAccess(for: .microphone)
                    }
                    SystemCalendarSyncService.shared.syncEvents(into: store, scope: store.calendarScope)
                    await SystemRemindersSyncService.shared.syncReminders(into: store, scope: store.remindersScope)
                    NSApp.activate(ignoringOtherApps: true)
                    for win in NSApp.windows where win.title.contains("Purah") {
                        win.makeKeyAndOrderFront(nil)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                    Text("permissions.grantAll".localized)
                        .fontWeight(.semibold)
                }
                .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(palette.primaryAccent)
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(palette.surfaceBackground)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(palette.borderColor.opacity(0.4), lineWidth: 1)
        )
    }

    private func sectionLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundColor(color)
            .textCase(.uppercase)
    }

    private var summaryText: String {
        let calOk = permissions.calendarStatus == .authorized
        let remOk = permissions.remindersStatus == .authorized
        if calOk && remOk {
            return "permissions.summary.allAuthorized".localized
        } else if calOk || remOk {
            return "permissions.summary.partial".localized
        } else {
            return "permissions.summary.none".localized
        }
    }

    @ViewBuilder
    private func dynamicPermissionCard(
        permission: PluginPermission,
        manifests: [PurahPluginManifest]
    ) -> some View {
        let status = permissions.status(for: permission)

        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Icon + Title + Status + Action
            HStack(spacing: 12) {
                Image(systemName: permission.icon)
                    .font(.system(size: 20))
                    .foregroundColor(palette.primaryAccent)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(permission.rawValue)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(tokens.hudPrimaryInk)

                        Text(status.title)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(statusColor(status).opacity(0.15))
                            .foregroundColor(statusColor(status))
                            .cornerRadius(4)
                    }

                    Text(permission.securityDescription)
                        .font(.caption2)
                        .foregroundColor(tokens.hudSecondaryInk)
                }

                Spacer()

                if status == .standardCapability {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 10))
                        Text("permissions.status.ready".localized)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    }
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(tokens.hudSecondaryInk.opacity(0.12))
                    .cornerRadius(4)
                } else if status == .authorized {
                    HStack(spacing: 8) {
                        if permission == .hardwareControl {
                            Button("permissions.hardwareControl.uninstall".localized) {
                                Task {
                                    _ = await HardwareControlService.shared.uninstallHelper()
                                    permissions.refreshStatuses()
                                }
                            }
                            .buttonStyle(.bordered)
                            .font(.caption)
                        }
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(tokens.successAccent)
                            .font(.title3)
                    }
                } else if status == .requiresApproval || status == .denied {
                    if permission == .hardwareControl {
                        Button("permissions.action.openLoginItems".localized) {
                            permissions.openSystemSettings(for: permission.privacySettingsAnchor ?? "LoginItems")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(tokens.warningAccent)
                        .font(.caption)
                        .foregroundColor(tokens.warningAccent.contrastingSolidInk)
                    } else if let anchor = permission.privacySettingsAnchor {
                        Button("permissions.action.openPrivacySettings".localized) {
                            permissions.openSystemSettings(for: anchor)
                        }
                        .buttonStyle(.bordered)
                        .font(.caption)
                    } else {
                        Text("permissions.status.denied".localized)
                            .font(.caption2)
                            .foregroundColor(tokens.dangerAccent)
                    }
                } else {
                    Button("permissions.action.grantAccess".localized) {
                        Task {
                            _ = await permissions.requestAccess(for: permission)
                            if permission == .calendar {
                                SystemCalendarSyncService.shared.syncEvents(into: store)
                            } else if permission == .reminders {
                                await SystemRemindersSyncService.shared.syncReminders(into: store)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.primaryAccent)
                    .font(.caption)
                    .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                }
            }

            if permission == .hardwareControl && status == .requiresApproval {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "gearshape.2.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.warningAccent)
                        .padding(.top, 1)

                    Text("permissions.hardwareControl.loginItemsHint".localized)
                        .font(.system(size: 10))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.warningAccent.opacity(0.12))
                .cornerRadius(6)
            }

            if permission == .hardwareControl,
               let lastError = HardwareControlService.shared.status.lastError,
               !lastError.isEmpty {
                let errorAccent = status.isGranted ? tokens.warningAccent : tokens.hudSecondaryInk
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: status.isGranted ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(.system(size: 9.5))
                        .foregroundColor(errorAccent)
                        .padding(.top, 1)

                    Text(lastError)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(errorAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(errorAccent.opacity(status.isGranted ? 0.10 : 0.06))
                .cornerRadius(6)
            }

            // Row 2: Requesting Plugins Badges
            HStack(spacing: 6) {
                Text("permissions.requestedBy".localized)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)

                ForEach(manifests) { manifest in
                    HStack(spacing: 4) {
                        Image(systemName: manifest.systemIcon)
                            .font(.system(size: 8.5))
                        Text(manifest.displayName)
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tokens.hudSecondaryInk.opacity(0.12))
                    .cornerRadius(4)
                    .foregroundColor(tokens.hudPrimaryInk)
                }
            }

            // Row 3: Consequence / What won't work if denied
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundColor(status.isGranted ? tokens.hudSecondaryInk : tokens.warningAccent)
                    .padding(.top, 1)

                Text(permission.deniedImpactDescription)
                    .font(.system(size: 10))
                    .foregroundColor(status.isGranted ? tokens.hudSecondaryInk : tokens.warningAccent)
                    .lineLimit(2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(status.isGranted ? tokens.hudSecondaryInk.opacity(0.06) : tokens.warningAccent.opacity(0.10))
            .cornerRadius(6)
        }
        .padding(12)
        .background(palette.surfaceBackground)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(palette.borderColor.opacity(0.4), lineWidth: 1)
        )
    }

    /// Capability names plugins declared that this build has never heard of.
    /// The host cannot grant them — each one needs its own system API — but a
    /// silent drop would look like the plugin simply has no requirements.
    private var unsupportedDeclarations: [String] {
        PluginRegistry.shared.allCatalogPlugins
            .flatMap { entry in
                entry.manifest.unsupportedPermissions.map {
                    String(format: "permissions.unsupported".localized, entry.manifest.displayName, $0)
                }
            }
            .sorted()
    }

    private func statusColor(_ status: AccessStatus) -> Color {
        switch status {
        case .authorized: return tokens.successAccent
        case .standardCapability: return palette.primaryAccent
        case .notDetermined, .requiresApproval: return tokens.warningAccent
        case .denied, .restricted: return tokens.dangerAccent
        }
    }
}
