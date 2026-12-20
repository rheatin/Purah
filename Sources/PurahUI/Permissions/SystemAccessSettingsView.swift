// Sources/PurahUI/Permissions/SystemAccessSettingsView.swift
import SwiftUI
import PurahCore

public struct SystemAccessSettingsView: View {
    public let store: PurahWorkspaceStore
    private let onSelectPod: ((String) -> Void)?
    @State private var isGrantingAll = false
    private var permissions: PermissionManager {
        PermissionManager.shared
    }
    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        store: PurahWorkspaceStore,
        onSelectPod: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.onSelectPod = onSelectPod
    }

    /// Shared with the onboarding permission panel — see `PermissionInventory`.
    private var groupedPermissions: [PermissionGroup] {
        PermissionInventory.groups()
    }

    private var auditSummary: PermissionAuditSummary {
        PermissionAuditSummary.evaluate(groups: groupedPermissions) {
            permissions.status(for: $0)
        }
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
        .onAppear {
            permissions.refreshStatuses()
        }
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
                    .lineLimit(2)
            }
            Spacer()
            Button {
                permissions.refreshStatuses()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(6)
                    .background(tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.tactile)
            .help("help.refreshPermissions".localized)
            .accessibilityLabel("help.refreshPermissions".localized)
        }
        .padding(.horizontal, 4)
    }

    private var statusCard: some View {
        let summary = auditSummary
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let progressTint: Color = summary.allPrivacyGranted
            ? tokens.successAccent
            : (summary.needsAttention ? tokens.warningAccent : palette.primaryAccent)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("permissions.status.title".localized)
                            .font(tokens.bodyFont(size: 12, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)

                        if summary.promptableTotal > 0 {
                            Text(
                                SettingsUXCopy.format(
                                    "permissions.summary.progressFraction",
                                    "%d of %d granted",
                                    summary.grantedCount,
                                    summary.promptableTotal
                                )
                            )
                            .font(tokens.monoFont(size: 9.5, weight: .semibold))
                            .foregroundColor(progressTint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(progressTint.opacity(0.14))
                            .clipShape(Capsule())
                        }
                    }

                    Text(summaryText(for: summary))
                        .font(.caption2)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                if summary.allPrivacyGranted {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(tokens.successAccent)
                        Text(SettingsUXCopy.text("permissions.summary.allReadyBadge", "All Granted"))
                            .font(tokens.bodyFont(size: 11.5, weight: .semibold))
                            .foregroundColor(tokens.successAccent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(tokens.successAccent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
                } else if summary.hasDirectPromptPending {
                    Button {
                        guard !isGrantingAll else { return }
                        isGrantingAll = true
                        Task { @MainActor in
                            defer { isGrantingAll = false }
                            let promptable = PermissionInventory.promptable()
                            let needsCalendar = promptable.contains { $0.permission == .calendar }
                                && permissions.status(for: .calendar) == .notDetermined
                            let needsReminders = promptable.contains { $0.permission == .reminders }
                                && permissions.status(for: .reminders) == .notDetermined
                            if needsCalendar {
                                _ = await permissions.requestAccess(for: .calendar)
                            }
                            if needsReminders {
                                _ = await permissions.requestAccess(for: .reminders)
                            }
                            if promptable.contains(where: { $0.permission == .microphone }),
                               permissions.status(for: .microphone) == .notDetermined {
                                _ = await permissions.requestAccess(for: .microphone)
                            }
                            if permissions.status(for: .calendar) == .authorized {
                                SystemCalendarSyncService.shared.syncEvents(into: store, scope: store.calendarScope)
                            }
                            if permissions.status(for: .reminders) == .authorized {
                                await SystemRemindersSyncService.shared.syncReminders(into: store, scope: store.remindersScope)
                            }
                            NSApp.activate(ignoringOtherApps: true)
                            for win in NSApp.windows where win.title.contains("Purah") {
                                win.makeKeyAndOrderFront(nil)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isGrantingAll {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "checkmark.seal.fill")
                            }
                            Text("permissions.grantAll".localized)
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.primaryAccent)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    }
                    .buttonStyle(.tactile)
                    .disabled(isGrantingAll)
                } else {
                    Button {
                        let anchor = firstUnresolvedSettingsAnchor() ?? "Privacy"
                        permissions.openSystemSettings(for: anchor)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "gearshape.fill")
                            Text("permissions.action.openPrivacySettings".localized)
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(tokens.warningAccent.contrastingSolidInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(tokens.warningAccent)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    }
                    .buttonStyle(.tactile)
                }
            }

            if summary.promptableTotal > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(tokens.hudPrimaryInk.opacity(0.08))
                            .frame(height: 5)
                        Capsule()
                            .fill(progressTint)
                            .frame(
                                width: max(geo.size.width * CGFloat(summary.progress), summary.grantedCount > 0 ? 8 : 0),
                                height: 5
                            )
                            .animation(reduceMotion ? nil : PurahMotionPolicy.surface, value: summary.progress)
                    }
                }
                .frame(height: 5)
                .accessibilityElement()
                .accessibilityLabel("permissions.status.title".localized)
                .accessibilityValue(
                    SettingsUXCopy.format(
                        "permissions.summary.progressFraction",
                        "%d of %d granted",
                        summary.grantedCount,
                        summary.promptableTotal
                    )
                )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(tokens.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    private func firstUnresolvedSettingsAnchor() -> String? {
        for group in groupedPermissions {
            let status = permissions.status(for: group.permission)
            if !status.isGranted, let anchor = group.permission.privacySettingsAnchor {
                return anchor
            }
        }
        return nil
    }

    private func sectionLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(tokens.monoFont(size: 9, weight: .semibold))
            .tracking(tokens.labelTracking)
            .foregroundColor(color)
            .textCase(.uppercase)
    }

    private func summaryText(for summary: PermissionAuditSummary) -> String {
        if summary.allPrivacyGranted {
            if summary.backgroundServiceStatus == .requiresApproval {
                return SettingsUXCopy.text(
                    "permissions.summary.allPrivacyButLoginItem",
                    "All privacy permissions are authorized. Approve the Purah background helper in Login Items to unlock hardware controls."
                )
            }
            return "permissions.summary.allAuthorized".localized
        }
        if summary.attentionCount > 0 {
            return SettingsUXCopy.format(
                "permissions.summary.needsAttention",
                "%d permission(s) denied or restricted in macOS Privacy & Security. Open System Settings to re-enable.",
                summary.attentionCount
            )
        }
        if summary.grantedCount > 0 {
            return SettingsUXCopy.format(
                "permissions.summary.partialRemaining",
                "%d remaining privacy permission(s) can be enabled below to unlock full sync and ambient perception.",
                summary.pendingCount
            )
        }
        return "permissions.summary.none".localized
    }

    @ViewBuilder
    private func dynamicPermissionCard(
        permission: PluginPermission,
        manifests: [PurahPluginManifest]
    ) -> some View {
        let status = permissions.status(for: permission)
        let cardRadius = CGFloat(tokens.geometry.cardRadius)

        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Icon + Title + Status + Action
            HStack(spacing: 12) {
                Image(systemName: permission.icon)
                    .font(.system(size: 20))
                    .foregroundColor(palette.primaryAccent)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(PermissionGuidance.localizedName(for: permission))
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
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                permissionActionControl(permission: permission, status: status)
            }

            if let hint = PermissionGuidance.setupHint(for: permission, status: status) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: permission == .hardwareControl ? "gearshape.2.fill" : "info.circle.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(status == .notDetermined ? palette.primaryAccent : tokens.warningAccent)
                        .padding(.top, 1)

                    Text(hint)
                        .font(.system(size: 10))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (status == .notDetermined ? palette.primaryAccent : tokens.warningAccent)
                        .opacity(0.10)
                )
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

            // Row 2: Requesting Plugins Badges (wraps cleanly & jumps to pod page)
            PermissionBadgeFlowLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                Text("permissions.requestedBy".localized)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.vertical, 2)

                ForEach(manifests) { manifest in
                    requestingPluginBadge(manifest)
                }
            }

            // Row 3: Consequence / What won't work if denied
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: status.isGranted ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundColor(status.isGranted ? tokens.hudSecondaryInk : tokens.warningAccent)
                    .padding(.top, 1)

                Text(permission.deniedImpactDescription)
                    .font(.system(size: 10))
                    .foregroundColor(status.isGranted ? tokens.hudSecondaryInk : tokens.warningAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(status.isGranted ? tokens.hudSecondaryInk.opacity(0.06) : tokens.warningAccent.opacity(0.10))
            .cornerRadius(6)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(tokens.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    @ViewBuilder
    private func permissionActionControl(permission: PluginPermission, status: AccessStatus) -> some View {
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
                } else if let anchor = permission.privacySettingsAnchor {
                    Button {
                        permissions.openSystemSettings(for: anchor)
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 11))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help(
                        SettingsUXCopy.format(
                            "permissions.action.reviewInSystemSettings",
                            "Review %@ in System Settings",
                            PermissionGuidance.localizedName(for: permission)
                        )
                    )
                    .accessibilityLabel(
                        SettingsUXCopy.format(
                            "permissions.action.reviewInSystemSettings",
                            "Review %@ in System Settings",
                            PermissionGuidance.localizedName(for: permission)
                        )
                    )
                }
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(tokens.successAccent)
                    .font(.title3)
                    .accessibilityLabel("permissions.status.authorized".localized)
            }
        } else if status == .requiresApproval || status == .denied || status == .restricted {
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
                Text(status.title)
                    .font(.caption2)
                    .foregroundColor(tokens.dangerAccent)
            }
        } else {
            HStack(spacing: 6) {
                if (permission == .accessibility || permission == .screenRecording),
                   let anchor = permission.privacySettingsAnchor {
                    Button("permissions.action.openPrivacySettings".localized) {
                        permissions.openSystemSettings(for: anchor)
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                }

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
    }

    @ViewBuilder
    private func requestingPluginBadge(_ manifest: PurahPluginManifest) -> some View {
        let badgeContent = HStack(spacing: 4) {
            Image(systemName: manifest.systemIcon)
                .font(.system(size: 8.5))
            Text(manifest.displayName)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            if onSelectPod != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(tokens.hudSecondaryInk.opacity(0.12))
        .cornerRadius(4)
        .foregroundColor(tokens.hudPrimaryInk)

        if let onSelectPod {
            Button {
                onSelectPod(manifest.id)
            } label: {
                badgeContent
            }
            .buttonStyle(.tactile)
            .help(
                SettingsUXCopy.format(
                    "permissions.openPodSettingsHelp",
                    "Open %@ settings",
                    manifest.displayName
                )
            )
            .accessibilityLabel(
                SettingsUXCopy.format(
                    "permissions.openPodSettingsHelp",
                    "Open %@ settings",
                    manifest.displayName
                )
            )
        } else {
            badgeContent
        }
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

/// Wrapping horizontal layout for plugin capability pills so long lists never
/// clip past the right edge of a permission card.
private struct PermissionBadgeFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + horizontalSpacing + size.width > maxWidth {
                totalHeight += rowHeight + verticalSpacing
                widestRow = max(widestRow, rowWidth)
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = rowWidth == 0 ? size.width : rowWidth + horizontalSpacing + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }

        totalHeight += rowHeight
        widestRow = max(widestRow, rowWidth)
        return CGSize(width: min(widestRow, maxWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
