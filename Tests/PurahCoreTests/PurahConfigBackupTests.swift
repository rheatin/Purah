// Tests/PurahCoreTests/PurahConfigBackupTests.swift
import Testing
import Foundation
import AppKit
@testable import PurahCore
@testable import PurahApp

@Suite("Configuration Backup & Reset Tests")
@MainActor
struct PurahConfigBackupTests {

    @Test("PurahConfigValue codable round-trip")
    func testConfigValueCodable() throws {
        let stringVal = PurahConfigValue.string("Purah Pad")
        let intVal = PurahConfigValue.int(42)
        let doubleVal = PurahConfigValue.double(3.14159)
        let boolVal = PurahConfigValue.bool(true)
        let arrVal = PurahConfigValue.stringArray(["ai", "vitals", "shelf"])
        let dataVal = PurahConfigValue.dataBase64("SGVsbG8gV29ybGQ=")

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let encoded = try encoder.encode([stringVal, intVal, doubleVal, boolVal, arrVal, dataVal])
        let decoded = try decoder.decode([PurahConfigValue].self, from: encoded)

        #expect(decoded.count == 6)
        #expect(decoded[0] == stringVal)
        #expect(decoded[1] == intVal)
        #expect(decoded[2] == doubleVal)
        #expect(decoded[3] == boolVal)
        #expect(decoded[4] == arrVal)
        #expect(decoded[5] == dataVal)
    }

    @Test("Export backup contains purah settings and valid metadata")
    func testExportBackup() throws {
        let suite = TestDefaults.uniqueName("test_export")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        store.setCustomPodWidth(460.0, forPodId: "notes")
        store.railBarWidth = 10.0
        store.savePersistentState()

        let data = try PurahConfigBackupManager.exportBackupData(from: store, defaults: defaults)
        #expect(!data.isEmpty)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(PurahConfigurationBackup.self, from: data)

        #expect(backup.schemaVersion == PurahConfigBackupManager.currentSchemaVersion)
        // Metadata must track the shipping version, not a stale literal.
        #expect(backup.appVersion == PurahCore.version)
        #expect(backup.settings["purah.customPodWidths"] != nil)
        #expect(backup.settings["purah.railBarWidth"] == .double(10.0))
    }

    @Test("Import backup round-trip restores store state and settings")
    func testImportBackupRoundTrip() throws {
        let suiteA = TestDefaults.uniqueName("test_import_src")
        let defaultsA = TestDefaults.make(suiteA)
        let storeA = PurahWorkspaceStore(userDefaults: defaultsA)

        storeA.setCustomPodWidth(480.0, forPodId: "notes")
        storeA.railBarWidth = 12.0
        defaultsA.set("zh-Hans", forKey: "purah.appLanguage")
        storeA.savePersistentState()

        let exportedData = try PurahConfigBackupManager.exportBackupData(from: storeA, defaults: defaultsA)

        let suiteB = TestDefaults.uniqueName("test_import_dst")
        let defaultsB = TestDefaults.make(suiteB)
        let storeB = PurahWorkspaceStore(userDefaults: defaultsB)

        try PurahConfigBackupManager.importBackupData(exportedData, into: storeB, defaults: defaultsB)

        #expect(storeB.customPodWidths["notes"] == 480.0)
        #expect(storeB.effectiveDrawerWidth(podId: "notes") == 480.0)
        #expect(storeB.railBarWidth == 12.0)
        #expect(defaultsB.string(forKey: "purah.appLanguage") == "zh-Hans")
    }

    @Test("Reset to factory defaults restores defaults and sets didAutoInstallAIPlugin")
    func testResetToFactoryDefaults() {
        let suite = TestDefaults.uniqueName("test_reset")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        store.setCustomPodWidth(480.0, forPodId: "notes")
        store.railBarWidth = 16.0
        store.leftRailPage = 2
        defaults.set("custom_val", forKey: "purah.customKey")
        store.savePersistentState()

        PurahConfigBackupManager.resetToFactoryDefaults(store: store, defaults: defaults)

        #expect(store.customPodWidths.isEmpty)
        #expect(store.effectiveDrawerWidth(podId: "notes") == 400.0)
        #expect(store.railBarWidth == 4.0)
        #expect(store.leftRailPage == 0)
        #expect(defaults.string(forKey: "purah.customKey") == nil)
        #expect(defaults.bool(forKey: "purah.didAutoInstallAIPlugin") == true)
        #expect(store.pods.contains(where: { $0.id == "ai" && $0.isEnabled }))
    }

    @Test("A factory reset resets the settings nobody remembered to set by hand")
    func testResetClearsEveryPersistedSetting() {
        let suite = TestDefaults.uniqueName("test_reset_full")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        // Settings that live outside the handful the old reset assigned. The
        // reset used to clear the keys and then save, so `savePersistentState`
        // wrote these straight back from the live store — a reset that undid
        // almost nothing.
        store.quietHours = QuietHours(isEnabled: true, startMinute: 22 * 60, endMinute: 7 * 60)
        store.alertStyleOverride = .sonarWave
        store.isAppProfileSwitchingEnabled = true
        store.isToastSoundEnabled = false
        store.setAlertChannel(.toast, isEnabled: false, forPodId: "ai")
        store.customExitGraceMs = 500.0
        store.isTrackpadHapticsEnabled = false
        store.savePersistentState()

        PurahConfigBackupManager.resetToFactoryDefaults(store: store, defaults: defaults)

        #expect(store.quietHours.isEnabled == false, "quiet hours survived the reset")
        #expect(store.alertStyleOverride == nil)
        #expect(store.podAlertChannels.isEmpty)
        #expect(store.isAppProfileSwitchingEnabled == false)
        #expect(store.isToastSoundEnabled == true)
        #expect(store.customExitGraceMs == 180.0)
        #expect(store.isTrackpadHapticsEnabled == true)

        // And it must be the value on disk too, not just in memory: reloading
        // from the same defaults has to produce the same fresh install.
        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded.quietHours.isEnabled == false)
        #expect(reloaded.alertStyleOverride == nil)
        #expect(reloaded.podAlertChannels.isEmpty)
        #expect(reloaded.customExitGraceMs == 180.0)
    }

    @Test("Auto-installs and enables AI plugin for existing users lacking it in saved pods")
    func testAIPluginMigrationForExistingUsers() {
        let suite = TestDefaults.uniqueName("test_ai_migration")
        let defaults = TestDefaults.make(suite)

        // Simulate legacy user who saved pods before AI plugin was added
        let legacyPods = [
            SlotPod(id: "vitals", name: "Vitals", systemIcon: "bolt", edge: .left, range: .init(start: 0.1, length: 0.2), ambientStyle: .progressTimeline, preferredZone: .glance, ergonomicWeight: 30),
            SlotPod(id: "music", name: "Music", systemIcon: "music.note", edge: .right, range: .init(start: 0.1, length: 0.2), ambientStyle: .waveLevelMeter, preferredZone: .quickFlick, ergonomicWeight: 25)
        ]
        let encodedPods = try! JSONEncoder().encode(legacyPods)
        defaults.set(encodedPods, forKey: "purah.pods")
        defaults.set(["vitals", "music"], forKey: "purah.installedPluginIds")
        #expect(defaults.bool(forKey: "purah.didAutoInstallAIPlugin") == false)

        // Loading workspace store should add AI pod and keep it enabled
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let aiPod = store.pods.first(where: { $0.id == "ai" })
        #expect(aiPod != nil)
        #expect(aiPod?.isEnabled == true)

        // PluginMarketManager should auto-install AI
        let market = PluginMarketManager(store: store, userDefaults: defaults)
        #expect(market.isInstalled(id: "ai"))
        #expect(market.isEnabled(id: "ai"))
        #expect(defaults.bool(forKey: "purah.didAutoInstallAIPlugin") == true)
    }
}

@Suite("Onboarding & Launch At Login Tests")
@MainActor
struct OnboardingAndLaunchAtLoginTests {

    @Test("startInteractiveOnboarding disables all pods and enters live editing")
    func testStartInteractiveOnboarding() {
        let suite = TestDefaults.uniqueName("test_onboarding_start")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        #expect(store.pods.contains(where: { $0.isEnabled }))

        store.startInteractiveOnboarding(clearAllPods: true)

        #expect(store.isOnboardingGuideActive == true)
        #expect(store.isLiveRailEditingMode == true)
        #expect(store.onboardingStep == .feelTheEdge)
        #expect(store.pods.allSatisfy { !$0.isEnabled })
        #expect(store.leftRailPage == 0)
        #expect(store.rightRailPage == 0)
    }

    @Test("Quitting the guide halfway and relaunching brings it back")
    func testRelaunchMidGuideResumesOnboarding() {
        let suite = TestDefaults.uniqueName("test_onboarding_resume")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = PurahWorkspaceStore(userDefaults: defaults)
        first.startInteractiveOnboarding(clearAllPods: false)
        #expect(first.hasCompletedOnboarding == false)

        // `startInteractiveOnboarding` saves the pods, so the next launch sees
        // "pods exist, no completion flag". That profile is a pre-guide upgrade
        // only when the guide was never started; a started guide must survive.
        let second = PurahWorkspaceStore(userDefaults: defaults)
        #expect(second.hasCompletedOnboarding == false)
    }

    @Test("Leaving the sculptor mid-guide pauses the guide instead of finishing it")
    func testExitSculptorDoesNotCompleteOnboarding() {
        let suite = TestDefaults.uniqueName("test_onboarding_esc")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.startInteractiveOnboarding(clearAllPods: false)
        #expect(store.isLiveRailEditingMode == true)

        store.setLiveRailEditingMode(false)

        #expect(store.isOnboardingGuideActive == false)
        #expect(store.hasCompletedOnboarding == false)
    }

    @Test("A pre-guide profile with saved pods still skips the guide")
    func testLegacyProfileSkipsGuide() throws {
        let suite = TestDefaults.uniqueName("test_onboarding_legacy")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // This is what a profile from before the guide looks like: pods were
        // saved by a version that had no completion flag at all.
        let pods = try JSONEncoder().encode(PurahWorkspaceStore.defaultPods())
        defaults.set(pods, forKey: "purah.pods")
        #expect(defaults.object(forKey: "purah.hasCompletedOnboarding") == nil)

        let store = PurahWorkspaceStore(userDefaults: defaults)
        #expect(store.hasCompletedOnboarding == true)
    }

    @Test("Step navigation and rehearsal mechanisms")
    func testStepNavigationAndRehearsals() {
        let suite = TestDefaults.uniqueName("test_onboarding_nav")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        store.startInteractiveOnboarding(clearAllPods: true)
        #expect(store.onboardingStep == .feelTheEdge)

        store.nextOnboardingStep()
        #expect(store.onboardingStep == .pickOrCustomRig)

        store.nextOnboardingStep()
        #expect(store.onboardingStep == .coreGrammar)

        store.previousOnboardingStep()
        #expect(store.onboardingStep == .pickOrCustomRig)

        store.skipCurrentOnboardingStep()
        #expect(store.onboardingStep == .coreGrammar)

        // Test sample pods mounting rehearsal
        store.rehearseMountSamplePods()
        #expect(store.pods.contains(where: { $0.id == "vitals" && $0.isEnabled && $0.edge == .left }))
        #expect(store.pods.contains(where: { $0.id == "shelf" && $0.isEnabled && $0.edge == .left }))
        #expect(store.pods.contains(where: { $0.id == "calendar" && $0.isEnabled && $0.edge == .right }))
        #expect(store.pods.contains(where: { $0.id == "scripts" && $0.isEnabled && $0.edge == .right }))

        // Test stack merge rehearsal
        store.rehearseStackMerge()
        let leftPods = store.pods.filter { $0.edge == .left && $0.isEnabled }
        #expect(leftPods.count >= 2)
        let groupIds = leftPods.compactMap(\.majorGroupId)
        #expect(!groupIds.isEmpty)

        // Test pagination flip rehearsal
        store.rehearsePaginationFlip()
        #expect(store.isRightTopPortalRevealed == true)
        #expect(store.isRightBottomPortalRevealed == true)

        // Complete onboarding
        store.finishOnboarding(useRecommendedLayout: true)
        #expect(store.hasCompletedOnboarding == true)
        #expect(store.isOnboardingGuideActive == false)
        #expect(store.isLiveRailEditingMode == false)
        #expect(store.isRehearsingBreathingInSculptor == false)
        #expect(store.pods.contains(where: { $0.isEnabled }))
    }

    @Test("Skip all onboarding restores defaults and completes onboarding")
    func testSkipAllOnboardingAndLoadDefaults() {
        let suite = TestDefaults.uniqueName("test_onboarding_skip")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        store.startInteractiveOnboarding(clearAllPods: true)
        #expect(store.isOnboardingGuideActive == true)

        store.skipAllOnboardingAndLoadDefaults()
        #expect(store.hasCompletedOnboarding == true)
        #expect(store.isOnboardingGuideActive == false)
        #expect(store.isLiveRailEditingMode == false)
        #expect(store.pods.contains(where: { $0.id == "vitals" && $0.isEnabled }))
    }

    @Test("Starter onboarding preset mounts 5 legible core pods on page 0")
    func testStarterOnboardingPresetIsLegible() {
        let suite = TestDefaults.uniqueName("test_onboarding_starter_preset")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PurahWorkspaceStore(userDefaults: defaults)

        store.applyOnboardingRigPreset(.starter)

        let enabled = store.pods.filter(\.isEnabled)
        #expect(enabled.count == 5)
        let leftIds = Set(enabled.filter { $0.edge == .left }.map(\.id))
        let rightIds = Set(enabled.filter { $0.edge == .right }.map(\.id))
        #expect(leftIds == ["notes", "clipboard"])
        #expect(rightIds == ["todo", "music", "ai"])
        #expect(enabled.allSatisfy { $0.pageIndex == 0 && $0.majorGroupId == nil })
    }

    @Test("Reset to factory defaults with triggerOnboarding enters onboarding")
    func testResetToFactoryDefaultsWithOnboarding() {
        let suite = TestDefaults.uniqueName("test_reset_onboarding")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        PurahConfigBackupManager.resetToFactoryDefaults(store: store, defaults: defaults, triggerOnboarding: true)

        #expect(store.isOnboardingGuideActive == true)
        #expect(store.isLiveRailEditingMode == true)
        #expect(store.onboardingStep == .feelTheEdge)
        #expect(store.pods.contains(where: { $0.isEnabled }))
        #expect(store.pods.filter { $0.majorGroupId == "major_left_default" }.count == 3)
        #expect(store.pods.filter { $0.majorGroupId == "major_right_top" }.count == 2)
        #expect(store.pods.filter { $0.majorGroupId == "major_right_bottom" }.count == 3)
    }

    @Test("LaunchAtLoginService sets and saves preference")
    func testLaunchAtLoginService() {
        let suite = TestDefaults.uniqueName("launch_at_login_preference")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // No real registration: enabling this service in a test used to
        // register the test runner as a login item and write the person's own
        // `purah.launchAtLogin`.
        let service = LaunchAtLoginService(defaults: defaults, applyRegistration: { _ in })

        service.setEnabled(true)
        #expect(service.isEnabled == true)
        #expect(defaults.bool(forKey: "purah.launchAtLogin") == true)

        service.setEnabled(false)
        #expect(service.isEnabled == false)
        #expect(defaults.bool(forKey: "purah.launchAtLogin") == false)
    }

    @Test("Upgrading from v0.7.22 restores default stack groups if unstacked and no manual groups seeded")
    func testRestoreDefaultStacksMigration() throws {
        let suite = TestDefaults.uniqueName("test_restore_stacks")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // Simulate v0.7.22 store where all pods were unstacked (majorGroupId == nil)
        var unstackedPods = PurahWorkspaceStore.defaultPods()
        for i in unstackedPods.indices {
            unstackedPods[i].majorGroupId = nil
        }
        let data = try JSONEncoder().encode(unstackedPods)
        defaults.set(data, forKey: "purah.pods")
        defaults.set(false, forKey: "purah.didRestoreDefaultStacks_v0723")

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.loadPersistentState()

        #expect(defaults.bool(forKey: "purah.didRestoreDefaultStacks_v0723") == true)
        let leftDefaultPods = store.pods.filter { $0.majorGroupId == "major_left_default" }
        #expect(leftDefaultPods.count == 3)
        let rightTopPods = store.pods.filter { $0.majorGroupId == "major_right_top" }
        #expect(rightTopPods.count == 2)
        let rightBottomPods = store.pods.filter { $0.majorGroupId == "major_right_bottom" }
        #expect(rightBottomPods.count == 3)
    }

    @Test("Hands-on interactive mission completion flags and prerequisite staging")
    func testHandsOnMissionCompletionAndPrerequisiteStaging() {
        let suite = TestDefaults.uniqueName("test_onboarding_missions")
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        store.startInteractiveOnboarding(clearAllPods: true)
        #expect(store.onboardingStep == .feelTheEdge)
        #expect(store.isCurrentOnboardingMissionCompleted == false)

        // Act 1: Feel the Edge -> trigger edge drawer
        store.activateDrawer(podId: "vitals")
        #expect(store.onboardingDidTriggerEdgeDrawer == true)
        #expect(store.isCurrentOnboardingMissionCompleted == true)

        // Act 2: Pick or custom rig
        store.selectOnboardingStep(.pickOrCustomRig)
        store.mountPod(id: "vitals", to: .left)
        store.mountPod(id: "calendar", to: .right)
        #expect(store.isCurrentOnboardingMissionCompleted == true)

        // Act 3: Core grammar
        store.selectOnboardingStep(.coreGrammar)
        #expect(store.isCurrentOnboardingMissionCompleted == true)

        // Act 4: App context switch
        store.selectOnboardingStep(.appContextSwitch)
        #expect(store.isCurrentOnboardingMissionCompleted == true)

        // Act 5: Permissions
        store.selectOnboardingStep(.permissions)
        #expect(store.isCurrentOnboardingMissionCompleted == true)
    }

    @Test("EdgeMouseMonitor responds to live edge hover during onboarding rehearsals (Step 5 & Step 6)")
    func testEdgeMouseMonitorDuringOnboardingRehearsals() {
        let store = TestDefaults.makeWorkspaceStore("purahconfigbackuptests")
        store.startInteractiveOnboarding(clearAllPods: false)
        #expect(store.isOnboardingGuideActive == true)
        #expect(store.isLiveRailEditingMode == true)

        store.edgeTriggerMode = .hoverDwell
        store.edgeTriggerSensitivity = .agile // 0ms instant hover

        let monitor = EdgeMouseMonitor(store: store, coordinator: nil)
        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        monitor.customTargetVisibleRect = visibleRect

        // Act 1: Feel the Edge
        store.selectOnboardingStep(.feelTheEdge)
        #expect(store.isRehearsingBreathingInSculptor == true)
        #expect(store.onboardingDidTriggerEdgeDrawer == false)

        let leftLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: 900.0)
        guard let firstLeftPod = leftLayout.first else {
            #expect(Bool(false), "Left rail should have pods in feelTheEdge")
            return
        }
        let targetY = visibleRect.maxY - CGFloat(firstLeftPod.startY + firstLeftPod.spanH * 0.5)
        let edgePoint = NSPoint(x: 1.0, y: targetY)
        monitor.customCurrentMouseLocation = edgePoint

        let t0 = Date()
        monitor.processMouse(point: edgePoint, now: t0, customVelocity: .zero)
        monitor.processMouse(point: edgePoint, now: t0.addingTimeInterval(0.18), customVelocity: .zero)
        #expect(store.activeDrawerPodId != nil, "Active drawer should be opened by edge hover in feelTheEdge")
        #expect(store.onboardingDidTriggerEdgeDrawer == true, "onboardingDidTriggerEdgeDrawer should be set to true")
    }

    @Test("Non-destructive onboarding preserves user's mounted pods when navigating to Step 5 breathingDemo")
    func testOnboardingPreservesUserPodsInBreathingDemo() {
        let store = TestDefaults.makeWorkspaceStore("purahconfigbackuptests")
        store.startInteractiveOnboarding(clearAllPods: true)

        // User mounts custom pods in Step 1
        store.mountPod(id: "terminal", to: .left)
        store.mountPod(id: "notes", to: .left)
        store.mountPod(id: "music", to: .right)

        // Advance to Step 5 breathingDemo
        store.selectOnboardingStep(.breathingDemo)

        // User's custom pods must be preserved and NOT overwritten by 7-pod layout
        let leftPods = store.pods.filter { $0.edge == .left && $0.isEnabled }
        let rightPods = store.pods.filter { $0.edge == .right && $0.isEnabled }
        #expect(leftPods.map(\.id).contains("terminal"))
        #expect(leftPods.map(\.id).contains("notes"))
        #expect(rightPods.map(\.id).contains("music"))
        #expect(leftPods.count == 2)
        #expect(store.isUsingTemporaryDemoSandbox == false)
    }

    @Test("toggleTemporaryBreathingSandbox snapshots user pods and restores exact layout")
    func testTemporaryBreathingSandboxSnapshotAndRestore() {
        let store = TestDefaults.makeWorkspaceStore("purahconfigbackuptests")
        store.startInteractiveOnboarding(clearAllPods: true)

        store.mountPod(id: "terminal", to: .left)
        store.mountPod(id: "notes", to: .left)
        store.mountPod(id: "music", to: .right)
        store.isDynamicBreathingEnabled = false

        store.selectOnboardingStep(.breathingDemo)

        // Toggle on the 7-pod sandbox
        store.toggleTemporaryBreathingSandbox()
        #expect(store.isUsingTemporaryDemoSandbox == true)
        #expect(store.isDynamicBreathingEnabled == true)
        let sandboxLeft = store.pods.filter { $0.edge == .left && $0.isEnabled }
        #expect(sandboxLeft.count == 7)

        // Toggle off / restore user snapshot
        store.toggleTemporaryBreathingSandbox()
        #expect(store.isUsingTemporaryDemoSandbox == false)
        #expect(store.isDynamicBreathingEnabled == false)
        let restoredLeft = store.pods.filter { $0.edge == .left && $0.isEnabled }
        let restoredRight = store.pods.filter { $0.edge == .right && $0.isEnabled }
        #expect(restoredLeft.map(\.id).contains("terminal"))
        #expect(restoredLeft.map(\.id).contains("notes"))
        #expect(restoredLeft.count == 2)
        #expect(restoredRight.map(\.id).contains("music"))

        // Also test: opening sandbox then advancing to Step 6 auto-restores
        store.toggleTemporaryBreathingSandbox()
        #expect(store.isUsingTemporaryDemoSandbox == true)
        store.selectOnboardingStep(.antiTouchCalibration)
        #expect(store.isUsingTemporaryDemoSandbox == false)
        let afterStep6Left = store.pods.filter { $0.edge == .left && $0.isEnabled }
        #expect(afterStep6Left.map(\.id).contains("terminal"))
        #expect(afterStep6Left.map(\.id).contains("notes"))
    }

    @Test("isGateTelemetryTrackingEnabled evaluates onboarding calibration and interaction settings telemetry")
    func testGateTelemetryTrackingEvaluation() {
        let store = TestDefaults.makeWorkspaceStore("purahconfigbackuptests")
        store.isOnboardingGuideActive = false
        store.isInteractionSettingsTelemetryActive = false
        #expect(store.isGateTelemetryTrackingEnabled == false)

        store.isInteractionSettingsTelemetryActive = true
        #expect(store.isGateTelemetryTrackingEnabled == true)

        store.isInteractionSettingsTelemetryActive = false
        store.isOnboardingGuideActive = true
        store.onboardingStep = .feelTheEdge
        #expect(store.isGateTelemetryTrackingEnabled == true)

        store.onboardingStep = .pickOrCustomRig
        #expect(store.isGateTelemetryTrackingEnabled == false)
    }
}
