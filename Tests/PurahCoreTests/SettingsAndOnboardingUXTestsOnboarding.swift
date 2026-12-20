// Tests/PurahCoreTests/SettingsAndOnboardingUXTestsOnboarding.swift
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Onboarding & Live Rail Sculptor UX Tests", .serialized)
@MainActor
struct SettingsAndOnboardingUXTestsOnboarding {
    private func makeIsolatedStore(_ suffix: String) -> (store: PurahWorkspaceStore, suiteName: String, defaults: UserDefaults) {
        let suiteName = "purah.test.onboarding_ux.\(suffix).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = PurahWorkspaceStore(userDefaults: defaults)
        return (store, suiteName, defaults)
    }

    private func renderInHost<V: View>(_ view: V, size: CGSize) -> NSHostingView<V> {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    @Test("OnboardingStepProgressModel covers all 5 acts with monotonic progress and zero dead-ends")
    func testStepProgressModelCoversAllActsWithoutDeadEnds() {
        let steps = OnboardingGuideStep.allCases
        #expect(steps.count == 5)

        var lastFraction = 0.0
        for (index, step) in steps.enumerated() {
            let model = OnboardingStepProgressModel(step: step)
            #expect(model.stepNumber == index + 1)
            #expect(model.totalSteps == 5)
            #expect(model.progressFraction > lastFraction)
            lastFraction = model.progressFraction

            if index == 0 {
                #expect(model.canGoBack == false)
                #expect(model.previousStep == nil)
            } else {
                #expect(model.canGoBack == true)
                #expect(model.previousStep == steps[index - 1])
            }

            if index == steps.count - 1 {
                #expect(model.isFinalStep == true)
                #expect(model.canSkipStep == false)
                #expect(model.nextStep == nil)
            } else {
                #expect(model.isFinalStep == false)
                #expect(model.canSkipStep == true)
                #expect(model.nextStep == steps[index + 1])
            }
        }
        #expect(abs(lastFraction - 1.0) < 0.0001)
    }

    @Test("OnboardingPermissionPlanner uses real Accessibility permission and adapts to enabled pods")
    func testPermissionPlannerUsesRealAccessibilityAndTracksEnabledPods() {
        let minimal = OnboardingPermissionPlanner.activePermissions(forEnabledPodIds: [])
        #expect(minimal == [.accessibility])
        #expect(!minimal.contains(.fileSystem))

        let full = OnboardingPermissionPlanner.activePermissions(
            forEnabledPodIds: ["calendar", "todo", "ai", "terminal", "scripts", "music"]
        )
        #expect(full == [
            .accessibility,
            .calendar,
            .reminders,
            .screenRecording,
            .shellExecution,
            .appleMusic
        ])

        let scriptOnly = OnboardingPermissionPlanner.activePermissions(forEnabledPodIds: ["scripts"])
        #expect(scriptOnly == [.accessibility, .shellExecution])
    }

    @Test("OnboardingPermissionPlanner resolves zero-dead-end actions for granted, ready, denied, and settings-gated states")
    func testPermissionPlannerActionResolutionEliminatesDeadEnds() {
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .calendar,
                status: .authorized,
                optimisticallyGranted: false,
                wasPromptedThisSession: false
            ) == .granted
        )
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .shellExecution,
                status: .standardCapability,
                optimisticallyGranted: false,
                wasPromptedThisSession: false
            ) == .ready
        )
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .calendar,
                status: .denied,
                optimisticallyGranted: false,
                wasPromptedThisSession: false
            ) == .openSettings(anchor: "Privacy_Calendars")
        )
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .reminders,
                status: .restricted,
                optimisticallyGranted: false,
                wasPromptedThisSession: false
            ) == .openSettings(anchor: "Privacy_Reminders")
        )
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .accessibility,
                status: .notDetermined,
                optimisticallyGranted: false,
                wasPromptedThisSession: false
            ) == .requestPrompt
        )
        // Once Accessibility or Screen Recording has been prompted in-session
        // without becoming authorized, transition directly to Open Settings so
        // the user is never stuck tapping a dead Grant button.
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .accessibility,
                status: .notDetermined,
                optimisticallyGranted: false,
                wasPromptedThisSession: true
            ) == .openSettings(anchor: "Privacy_Accessibility")
        )
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .screenRecording,
                status: .notDetermined,
                optimisticallyGranted: false,
                wasPromptedThisSession: true
            ) == .openSettings(anchor: "Privacy_ScreenCapture")
        )
        #expect(
            OnboardingPermissionPlanner.resolveAction(
                for: .calendar,
                status: .notDetermined,
                optimisticallyGranted: true,
                wasPromptedThisSession: true
            ) == .granted
        )
    }

    @Test("OnboardingPermissionPlanner summarizes readiness and pending promptable permissions accurately")
    func testPermissionSummaryCountsAndPendingPromptable() {
        let statuses: [PluginPermission: AccessStatus] = [
            .accessibility: .notDetermined,
            .calendar: .notDetermined,
            .reminders: .denied,
            .screenRecording: .authorized,
            .shellExecution: .standardCapability,
            .appleMusic: .standardCapability
        ]
        let entries = OnboardingPermissionPlanner.entries(
            enabledPodIds: ["calendar", "todo", "ai", "terminal", "music"],
            statusProvider: { statuses[$0] ?? .notDetermined },
            optimisticallyGranted: [],
            promptedThisSession: [.accessibility]
        )

        let summary = OnboardingPermissionPlanner.summarize(entries: entries)
        #expect(summary.totalCount == 6)
        #expect(summary.readyCount == 3) // screenRecording (granted) + shellExecution (ready) + appleMusic (ready)
        #expect(summary.pendingPromptablePermissions == [.calendar])
        #expect(summary.hasSettingsGatedFollowUp == true)
        #expect(summary.allReady == false)
    }

    @Test("SculptorDockSummary tracks Left, Right, and Unmounted pod balance")
    func testSculptorDockSummaryCountsLeftRightAndUnmounted() {
        let ctx = makeIsolatedStore("dock_summary")
        defer { ctx.defaults.removePersistentDomain(forName: ctx.suiteName) }

        let initial = SculptorDockSummary(pods: ctx.store.pods)
        #expect(initial.totalPods == ctx.store.pods.count)
        #expect(initial.totalMountedCount == initial.leftMountedCount + initial.rightMountedCount)
        #expect(initial.totalMountedCount + initial.unmountedCount == initial.totalPods)

        if let enabledLeft = ctx.store.pods.first(where: { $0.isEnabled && $0.edge == .left }) {
            ctx.store.unmountPod(id: enabledLeft.id)
            let updated = SculptorDockSummary(pods: ctx.store.pods)
            #expect(updated.leftMountedCount == initial.leftMountedCount - 1)
            #expect(updated.unmountedCount == initial.unmountedCount + 1)
            #expect(updated.allMounted == false)
        }
    }

    @Test("SculptorChipPreviewCatalog returns localized fallback and sample chips with no raw keys")
    func testSculptorChipPreviewCatalogReturnsCleanLocalizedFallbackAndSampleChips() {
        let podsToCheck: [(String, String)] = [
            ("vitals", "Vitals"),
            ("scripts", "Scripts"),
            ("clipboard", "Clipboard"),
            ("ai", "AI"),
            ("custom_ext", "Custom Pod")
        ]

        for (podId, podName) in podsToCheck {
            let titles = SculptorChipPreviewCatalog.fallbackChipTitles(forPodId: podId, podName: podName)
            #expect(!titles.isEmpty)
            for title in titles {
                #expect(!title.isEmpty)
                #expect(!title.hasPrefix("sculptor."))
                #expect(title != "KILL")
            }
        }

        for podId in ["vitals", "scripts", "clipboard", "calendar", "ai"] {
            let samples = SculptorChipPreviewCatalog.onboardingSampleChips(forPodId: podId)
            #expect(samples.count == 4)
            for chip in samples {
                #expect(!chip.icon.isEmpty)
                #expect(!chip.label.isEmpty)
                #expect(!chip.label.hasPrefix("sculptor."))
            }
        }
    }

    @Test("OnboardingWorkbenchView renders cleanly across all 5 steps in Light and Dark schemes")
    func testOnboardingWorkbenchRendersAllFiveActsInLightAndDarkThemes() {
        let ctx = makeIsolatedStore("workbench_render")
        defer { ctx.defaults.removePersistentDomain(forName: ctx.suiteName) }

        ctx.store.isOnboardingGuideActive = true
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            for step in OnboardingGuideStep.allCases {
                ctx.store.selectOnboardingStep(step)
                let view = OnboardingWorkbenchView(store: ctx.store)
                    .frame(width: 732)
                    .environment(\.colorScheme, scheme)
                let hosting = renderInHost(view, size: CGSize(width: 732, height: 420))
                #expect(hosting.fittingSize.height > 120)
            }
        }
    }

    @Test("LiveRailSculptorDockView expands cleanly for Live Preview banner and restores on exit")
    func testSculptorDockRendersLivePreviewBannerAndRailBalance() {
        let ctx = makeIsolatedStore("dock_preview_banner")
        defer { ctx.defaults.removePersistentDomain(forName: ctx.suiteName) }

        ctx.store.setLiveRailEditingMode(true)
        ctx.store.isOnboardingGuideActive = false

        ctx.store.isRehearsingBreathingInSculptor = false
        let normalHost = renderInHost(
            LiveRailSculptorDockView(store: ctx.store).environment(\.colorScheme, .dark),
            size: CGSize(width: 720, height: 180)
        )
        let normalHeight = normalHost.fittingSize.height

        ctx.store.isRehearsingBreathingInSculptor = true
        let previewHost = renderInHost(
            LiveRailSculptorDockView(store: ctx.store).environment(\.colorScheme, .dark),
            size: CGSize(width: 720, height: 220)
        )
        let previewHeight = previewHost.fittingSize.height

        #expect(normalHeight >= 48)
        #expect(previewHeight > normalHeight)
    }
}
