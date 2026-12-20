// Tests/PurahCoreTests/SettingsAndOnboardingUXTests.swift
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Settings, Permissions & Onboarding UX")
@MainActor
struct SettingsAndOnboardingUXTests {

    private func makeManifest(
        id: String,
        name: String,
        permissions: [PluginPermission]
    ) -> PurahPluginManifest {
        PurahPluginManifest(
            id: id,
            displayName: name,
            systemIcon: "square.grid.2x2",
            description: "Test pod",
            defaultEdge: .left,
            preferredZone: .glance,
            defaultColorHex: "#38BDF8",
            permissions: permissions
        )
    }

    // MARK: - Permission Audit & Rail Badge

    @Test("PermissionAuditSummary reflects all TCC permissions, not only Calendar and Reminders")
    func permissionAuditTracksEveryTCCPermission() {
        let groups = PermissionInventory.groups(manifests: [
            makeManifest(id: "calendar", name: "Calendar", permissions: [.calendar]),
            makeManifest(id: "todo", name: "Todo", permissions: [.reminders]),
            makeManifest(id: "ai", name: "AI", permissions: [.accessibility, .screenRecording]),
            makeManifest(id: "vitals", name: "Vitals", permissions: [.machTelemetry, .hardwareControl]),
            makeManifest(id: "shelf", name: "Shelf", permissions: [.fileSystem]),
        ])

        // Calendar & Reminders granted, but Accessibility & Screen Recording still pending.
        let partial = PermissionAuditSummary.evaluate(groups: groups) { permission in
            switch permission {
            case .calendar, .reminders: return .authorized
            case .accessibility, .screenRecording: return .notDetermined
            case .hardwareControl: return .notDetermined
            default: return .standardCapability
            }
        }
        #expect(partial.promptableTotal == 4)
        #expect(partial.grantedCount == 2)
        #expect(partial.pendingCount == 2)
        #expect(partial.attentionCount == 0)
        #expect(!partial.allPrivacyGranted)
        #expect(!partial.hasDirectPromptPending)
        #expect(partial.progress == 0.5)
        #expect(!partial.needsAttention)

        // Restricted & denied count as attention; hardwareControl requiresApproval flags needsAttention.
        let attention = PermissionAuditSummary.evaluate(groups: groups) { permission in
            switch permission {
            case .calendar: return .authorized
            case .reminders: return .restricted
            case .accessibility: return .denied
            case .screenRecording: return .notDetermined
            case .hardwareControl: return .requiresApproval
            default: return .standardCapability
            }
        }
        #expect(attention.promptableTotal == 4)
        #expect(attention.grantedCount == 1)
        #expect(attention.pendingCount == 1)
        #expect(attention.attentionCount == 2)
        #expect(attention.backgroundServiceStatus == .requiresApproval)
        #expect(attention.needsAttention)

        // All 4 promptable TCC permissions granted -> allPrivacyGranted == true.
        let complete = PermissionAuditSummary.evaluate(groups: groups) { permission in
            switch permission {
            case .calendar, .reminders, .accessibility, .screenRecording: return .authorized
            case .hardwareControl: return .notDetermined
            default: return .standardCapability
            }
        }
        #expect(complete.allPrivacyGranted)
        #expect(complete.progress == 1.0)
        #expect(!complete.needsAttention)
    }

    @Test("PermissionsRailBadge scopes to enabled pods and ignores opt-in unconfigured hardwareControl")
    func permissionsRailBadgeScoping() {
        let groups = PermissionInventory.groups(manifests: [
            makeManifest(id: "calendar", name: "Calendar", permissions: [.calendar]),
            makeManifest(id: "ai", name: "AI", permissions: [.accessibility, .screenRecording]),
            makeManifest(id: "vitals", name: "Vitals", permissions: [.machTelemetry, .hardwareControl]),
        ])

        // Calendar is denied, but only Vitals is enabled (hardwareControl is opt-in notDetermined).
        let vitalsOnly = PermissionsRailBadge.evaluate(
            groups: groups,
            enabledPodIds: ["vitals"]
        ) { permission in
            switch permission {
            case .calendar: return .denied
            case .accessibility, .screenRecording, .hardwareControl: return .notDetermined
            default: return .standardCapability
            }
        }
        #expect(vitalsOnly == PermissionsRailBadge(count: 0, severity: .none))

        // Enabling AI with pending Accessibility + Screen Recording shows quiet pending count 2.
        let aiPending = PermissionsRailBadge.evaluate(
            groups: groups,
            enabledPodIds: ["vitals", "ai"]
        ) { permission in
            switch permission {
            case .calendar: return .denied
            case .accessibility, .screenRecording, .hardwareControl: return .notDetermined
            default: return .standardCapability
            }
        }
        #expect(aiPending == PermissionsRailBadge(count: 2, severity: .pending))

        // Enabling Calendar (denied) escalates severity to attention with total count 3.
        let withDeniedCalendar = PermissionsRailBadge.evaluate(
            groups: groups,
            enabledPodIds: ["vitals", "ai", "calendar"]
        ) { permission in
            switch permission {
            case .calendar: return .denied
            case .accessibility, .screenRecording, .hardwareControl: return .notDetermined
            default: return .standardCapability
            }
        }
        #expect(withDeniedCalendar == PermissionsRailBadge(count: 3, severity: .attention))

        // Hardware control requiring Login Items approval escalates even on its own.
        let loginItemApproval = PermissionsRailBadge.evaluate(
            groups: groups,
            enabledPodIds: ["vitals"]
        ) { permission in
            permission == .hardwareControl ? .requiresApproval : .authorized
        }
        #expect(loginItemApproval == PermissionsRailBadge(count: 1, severity: .attention))
    }

    @Test("PermissionGuidance supplies macOS recovery guidance for all five TCC categories and Login Items")
    func permissionGuidanceCoverage() {
        let localization = LocalizationManager.shared
        let savedLanguage = localization.currentLanguage
        defer { localization.currentLanguage = savedLanguage }
        localization.currentLanguage = .english

        #expect(PermissionGuidance.setupHint(for: .calendar, status: .denied)?.contains("Full Access") == true)
        #expect(PermissionGuidance.setupHint(for: .calendar, status: .restricted) != nil)
        #expect(PermissionGuidance.setupHint(for: .calendar, status: .authorized) == nil)
        #expect(PermissionGuidance.setupHint(for: .calendar, status: .notDetermined) == nil)

        #expect(PermissionGuidance.setupHint(for: .reminders, status: .denied)?.contains("Reminders") == true)
        #expect(PermissionGuidance.setupHint(for: .microphone, status: .denied)?.contains("Microphone") == true)

        // Accessibility & Screen Recording need System Settings toggles even from notDetermined.
        #expect(PermissionGuidance.setupHint(for: .accessibility, status: .notDetermined)?.contains("Accessibility") == true)
        #expect(PermissionGuidance.setupHint(for: .screenRecording, status: .notDetermined)?.contains("Screen") == true)
        #expect(PermissionGuidance.setupHint(for: .screenRecording, status: .authorized) == nil)

        #expect(PermissionGuidance.setupHint(for: .hardwareControl, status: .requiresApproval) != nil)
        #expect(PermissionGuidance.setupHint(for: .hardwareControl, status: .notDetermined) == nil)
        #expect(PermissionGuidance.setupHint(for: .pasteboard, status: .standardCapability) == nil)
    }

    // MARK: - Preferences Sidebar Filter & Pod Permission Pointer

    @Test("SettingsPodIndex.filtered matches display name and id case-insensitively and preserves order")
    func railPodFilterMatching() {
        let entries = [
            SettingsPodIndexEntry(id: "calendar", displayName: "Calendar", icon: "calendar", isMounted: true, isEnabled: true),
            SettingsPodIndexEntry(id: "ai", displayName: "AI Assistant", icon: "sparkles", isMounted: true, isEnabled: true),
            SettingsPodIndexEntry(id: "clipboard", displayName: "Clipboard", icon: "doc.on.clipboard", isMounted: false, isEnabled: false),
        ]

        #expect(SettingsPodIndex.filtered(entries, query: "   ") == entries)
        #expect(SettingsPodIndex.filtered(entries, query: "cal").map(\.id) == ["calendar"])
        #expect(SettingsPodIndex.filtered(entries, query: "ASSIST").map(\.id) == ["ai"])
        #expect(SettingsPodIndex.filtered(entries, query: "clip").map(\.id) == ["clipboard"])
        #expect(SettingsPodIndex.filtered(entries, query: "nonexistent").isEmpty)
    }

    @Test("PodPermissionSummary creates read-only summaries only for pods with actionable TCC permissions")
    func podPermissionSummaryReadOnlyPointer() {
        let localization = LocalizationManager.shared
        let savedLanguage = localization.currentLanguage
        defer { localization.currentLanguage = savedLanguage }
        localization.currentLanguage = .english

        // Standard capabilities only -> no pointer card needed
        #expect(
            PodPermissionSummary.evaluate(
                permissions: [.appleMusic, .pasteboard, .fileSystem],
                statusFor: { _ in .standardCapability }
            ) == nil
        )

        let allGranted = PodPermissionSummary.evaluate(
            permissions: [.accessibility, .screenRecording],
            statusFor: { _ in .authorized }
        )
        #expect(allGranted == PodPermissionSummary.Result(text: "2 of 2 granted", needsAttention: false))

        let pending = PodPermissionSummary.evaluate(
            permissions: [.accessibility, .screenRecording],
            statusFor: { $0 == .accessibility ? .authorized : .notDetermined }
        )
        #expect(pending?.needsAttention == false)
        #expect(pending?.text.contains("1 of 2 granted") == true)
        #expect(pending?.text.contains("Screen Recording") == true)

        let denied = PodPermissionSummary.evaluate(
            permissions: [.calendar],
            statusFor: { _ in .denied }
        )
        #expect(denied?.needsAttention == true)
        #expect(denied?.text.contains("Calendar") == true)
    }

    // MARK: - General Settings Updater Summary

    @Test("GeneralUpdaterStatusSummary maps every updater state cleanly and prioritizes in-flight checks")
    func updaterStatusSummaryFormatting() {
        let localization = LocalizationManager.shared
        let savedLanguage = localization.currentLanguage
        defer { localization.currentLanguage = savedLanguage }
        localization.currentLanguage = .english

        #expect(GeneralUpdaterStatusSummary.resolve(state: .idle, isChecking: false) == nil)

        let checking = GeneralUpdaterStatusSummary.resolve(
            state: .upToDate(currentVersion: "0.11.0"),
            isChecking: true
        )
        #expect(checking?.tone == .neutral)
        #expect(checking?.text.contains("Checking") == true)

        let upToDate = GeneralUpdaterStatusSummary.resolve(
            state: .upToDate(currentVersion: "0.11.0"),
            isChecking: false
        )
        #expect(upToDate?.tone == .ok)
        #expect(upToDate?.text.contains("0.11.0") == true)
        #expect(upToDate?.downloadURL == nil)

        let downloadURL = URL(string: "https://example.com/Purah-0.12.0.zip")!
        let release = AppReleaseInfo(
            version: "0.12.0",
            releaseDate: Date(timeIntervalSince1970: 0),
            releaseNotes: "Notes",
            downloadURL: downloadURL
        )
        let available = GeneralUpdaterStatusSummary.resolve(
            state: .updateAvailable(release),
            isChecking: false
        )
        #expect(available?.tone == .accent)
        #expect(available?.installRelease == release)
        #expect(available?.downloadURL == nil)

        let manual = GeneralUpdaterStatusSummary.resolve(
            state: .manualUpdateRequired(release, reason: .missingChecksum),
            isChecking: false
        )
        #expect(manual?.tone == .warning)
        #expect(manual?.installRelease == nil)
        #expect(manual?.downloadURL == downloadURL)

        let failed = GeneralUpdaterStatusSummary.resolve(
            state: .failed(error: "Offline"),
            isChecking: false
        )
        #expect(failed?.tone == .warning)
        #expect(failed?.text.contains("Offline") == true)
    }

    // MARK: - Hotkey Recorder Validation & Conflict Protection

    @Test("ShortcutRecorderState reports inline guidance on bare keys and prevents Freeze/Sculptor collisions")
    func shortcutRecorderValidationAndCollisionPrevention() throws {
        let suite = TestDefaults.uniqueName("SettingsUX_Shortcuts")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PurahWorkspaceStore(userDefaults: defaults)

        let recorder = ShortcutRecorderState(target: .freeze)
        recorder.startRecording(store: store)
        #expect(recorder.isRecording)
        #expect(recorder.pulseOutline == false, "Pulse animation must start false so onChange animates false -> true")
        #expect(recorder.validationIssue == nil)

        // 1. Bare letter 'a' without modifiers sets .requiresModifier and keeps recording open
        let bareEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        ))
        _ = recorder.handleKeyDown(bareEvent, store: store)
        #expect(recorder.isRecording)
        #expect(recorder.validationIssue == .requiresModifier)

        // 2. Pressing the Sculptor hotkey while recording Freeze reports collision instead of overwriting
        let sculptorDefault = store.sculptorHotKeyShortcut
        var sculptorFlags: NSEvent.ModifierFlags = []
        if (sculptorDefault.modifiers & 0x1000) != 0 { sculptorFlags.insert(.control) }
        if (sculptorDefault.modifiers & 0x0800) != 0 { sculptorFlags.insert(.option) }
        if (sculptorDefault.modifiers & 0x0200) != 0 { sculptorFlags.insert(.shift) }
        if (sculptorDefault.modifiers & 0x0100) != 0 { sculptorFlags.insert(.command) }

        let collidingEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: sculptorFlags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "e",
            charactersIgnoringModifiers: "e",
            isARepeat: false,
            keyCode: UInt16(sculptorDefault.keyCode)
        ))
        let priorFreeze = store.hotKeyShortcut
        _ = recorder.handleKeyDown(collidingEvent, store: store)
        #expect(recorder.isRecording)
        #expect(recorder.validationIssue == .conflictsWithOther(.sculptor))
        #expect(store.hotKeyShortcut == priorFreeze)

        // 3. Pressing Escape cancels recording and clears validation issue
        let escEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        ))
        _ = recorder.handleKeyDown(escEvent, store: store)
        #expect(!recorder.isRecording)
        #expect(recorder.validationIssue == nil)
    }

    // MARK: - View Render Smoke Tests

    @Test("PreferencesView, SystemAccessSettingsView, and PurahEdgeGateMeterView render cleanly in isolated store")
    func upgradedSettingsViewsRenderCleanly() throws {
        let suite = TestDefaults.uniqueName("SettingsUX_Render")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PurahWorkspaceStore(userDefaults: defaults)

        let views: [AnyView] = [
            AnyView(PreferencesView(store: store, initialTab: .permissions)),
            AnyView(SystemAccessSettingsView(store: store, onSelectPod: { _ in })),
            AnyView(PurahEdgeGateMeterView(store: store)),
        ]

        for view in views {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 880, height: 620)
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            #expect(bitmap.pixelsWide > 0)
            #expect(bitmap.pixelsHigh > 0)
        }
    }
}
