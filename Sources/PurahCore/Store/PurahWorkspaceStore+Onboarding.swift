// Sources/PurahCore/Store/PurahWorkspaceStore+Onboarding.swift
import Foundation
import SwiftUI
import Observation

/// The interactive onboarding guide and its live rehearsal engine.
///
/// The largest self-contained block in `PurahWorkspaceStore`: it drives the
/// rehearsal timeline and the step-by-step coach, and touches the store only
/// through public state. Split out so the primary file stays about the rail.

extension PurahWorkspaceStore {
    public typealias OnboardingGateTelemetryState = PurahOnboardingStore.GateTelemetryState

    // MARK: - Onboarding State Forwarding Properties

    public var isOnboardingGuideActive: Bool {
        get { onboarding.isGuideActive }
        set { onboarding.isGuideActive = newValue }
    }

    public var onboardingStep: OnboardingGuideStep {
        get { onboarding.step }
        set { onboarding.step = newValue }
    }

    public var onboardingActiveGrammarSubstep: String {
        get { onboarding.activeGrammarSubstep }
        set { onboarding.activeGrammarSubstep = newValue }
    }

    public var isRehearsingBreathingInSculptor: Bool {
        get { onboarding.isRehearsingBreathingInSculptor }
        set {
            onboarding.isRehearsingBreathingInSculptor = newValue
            invalidateLayoutCache()
        }
    }

    var onboardingRehearsalTask: Task<Void, Never>? {
        get { onboarding.rehearsalTask }
        set { onboarding.rehearsalTask = newValue }
    }

    var userPodsSnapshotBeforeRehearsal: [SlotPod]? {
        get { onboarding.userPodsSnapshotBeforeRehearsal }
        set { onboarding.userPodsSnapshotBeforeRehearsal = newValue }
    }

    var userDynamicFlagBeforeRehearsal: Bool? {
        get { onboarding.userDynamicFlagBeforeRehearsal }
        set { onboarding.userDynamicFlagBeforeRehearsal = newValue }
    }

    public var isUsingTemporaryDemoSandbox: Bool {
        get { onboarding.isUsingTemporaryDemoSandbox }
        set { onboarding.isUsingTemporaryDemoSandbox = newValue }
    }

    public var isInteractionSettingsTelemetryActive: Bool {
        get { onboarding.isInteractionSettingsTelemetryActive }
        set { onboarding.isInteractionSettingsTelemetryActive = newValue }
    }

    public var isGateTelemetryTrackingEnabled: Bool {
        onboarding.isGateTelemetryTrackingEnabled
    }

    public var isOnboardingGuideShowingAmbientRail: Bool {
        onboarding.isShowingAmbientRail
    }

    public var onboardingDidCreateStack: Bool {
        get { onboarding.didCreateStack }
        set { onboarding.didCreateStack = newValue }
    }

    public var onboardingDidCreatePage: Bool {
        get { onboarding.didCreatePage }
        set { onboarding.didCreatePage = newValue }
    }

    public var onboardingDidSwitchPage: Bool {
        get { onboarding.didSwitchPage }
        set { onboarding.didSwitchPage = newValue }
    }

    public var onboardingBreathingHoveredPods: Set<String> {
        get { onboarding.breathingHoveredPods }
        set { onboarding.breathingHoveredPods = newValue }
    }

    public var onboardingDidSwitchTriggerMode: Bool {
        get { onboarding.didSwitchTriggerMode }
        set { onboarding.didSwitchTriggerMode = newValue }
    }

    public var onboardingDidTriggerEdgeDrawer: Bool {
        get { onboarding.didTriggerEdgeDrawer }
        set { onboarding.didTriggerEdgeDrawer = newValue }
    }

    public var onboardingGateState: OnboardingGateTelemetryState {
        get { onboarding.gateState }
        set { onboarding.gateState = newValue }
    }

    public var onboardingGateProgress: Double {
        get { onboarding.gateProgress }
        set { onboarding.gateProgress = newValue }
    }

    public var onboardingGateCurrentValue: Int {
        get { onboarding.gateCurrentValue }
        set { onboarding.gateCurrentValue = newValue }
    }

    public var onboardingGateTargetValue: Int {
        get { onboarding.gateTargetValue }
        set { onboarding.gateTargetValue = newValue }
    }

    public var isCurrentOnboardingMissionCompleted: Bool {
        switch onboardingStep {
        case .feelTheEdge:
            return onboardingDidTriggerEdgeDrawer
        case .pickOrCustomRig:
            return pods.contains { $0.edge == .left && $0.isEnabled } && pods.contains { $0.edge == .right && $0.isEnabled }
        case .coreGrammar:
            return true
        case .appContextSwitch:
            return true
        case .permissions:
            // Nothing to do is a completed mission: the step exists to offer a
            // choice, not to extract a grant.
            return true
        }
    }

    public var hasCompletedOnboarding: Bool {
        get { userDefaults.bool(forKey: "purah.hasCompletedOnboarding") }
        set { userDefaults.set(newValue, forKey: "purah.hasCompletedOnboarding") }
    }

    // MARK: - Interactive Onboarding Guide & Live Rehearsal Engine

    public func saveUserLayoutSnapshotIfNeeded() {
        if userPodsSnapshotBeforeRehearsal == nil {
            userPodsSnapshotBeforeRehearsal = pods
            userDynamicFlagBeforeRehearsal = isDynamicBreathingEnabled
        }
    }

    public func restoreUserLayoutSnapshotIfNeeded() {
        if let saved = userPodsSnapshotBeforeRehearsal {
            pods = saved
            userPodsSnapshotBeforeRehearsal = nil
        }
        if let savedDyn = userDynamicFlagBeforeRehearsal {
            isDynamicBreathingEnabled = savedDyn
            userDynamicFlagBeforeRehearsal = nil
        }
        isUsingTemporaryDemoSandbox = false
        let leftPageCount = max(paginatedPods(for: .left, totalHeight: max(Double(availableScreenHeight(for: .left)), 600.0)).count, 1)
        let rightPageCount = max(paginatedPods(for: .right, totalHeight: max(Double(availableScreenHeight(for: .right)), 600.0)).count, 1)
        if leftRailPage >= leftPageCount { leftRailPage = max(0, leftPageCount - 1) }
        if rightRailPage >= rightPageCount { rightRailPage = max(0, rightPageCount - 1) }
        // The demo pods are mounted with `mountPod`, which persists — so disk
        // held the sandbox layout while memory was put back. Write the restored
        // layout too, or the next launch opens on the demo rail.
        savePersistentState()
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()
    }

    public func toggleTemporaryBreathingSandbox() {
        if isUsingTemporaryDemoSandbox {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                restoreUserLayoutSnapshotIfNeeded()
            }
        } else {
            saveUserLayoutSnapshotIfNeeded()
            isUsingTemporaryDemoSandbox = true
            isDynamicBreathingEnabled = true
            let leftDemoIds = ["vitals", "shelf", "notes", "clipboard", "scripts", "terminal", "music"]
            setRailPage(0, for: .left)
            for id in leftDemoIds {
                mountPod(id: id, to: .left)
                if let idx = pods.firstIndex(where: { $0.id == id }) {
                    pods[idx].pageIndex = 0
                    pods[idx].majorGroupId = nil
                }
            }
            resetMajorGroups(for: .left)
            normalizePageRanges(for: .left)
            invalidateLayoutCache()
            onWindowsRebuildNeeded?()
        }
    }

    public func cancelOnboardingRehearsal() {
        onboardingRehearsalTask?.cancel()
        onboardingRehearsalTask = nil
        isRehearsingBreathingInSculptor = false
        restoreUserLayoutSnapshotIfNeeded()
        dismissActiveDrawer()
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()
    }

    public func applyDefaultStackGroups() {
        for idx in pods.indices {
            let id = pods[idx].id
            if id == "shelf" || id == "clipboard" || id == "notes" {
                pods[idx].majorGroupId = "major_left_default"
            } else if id == "calendar" || id == "todo" {
                pods[idx].majorGroupId = "major_right_top"
            } else if id == "terminal" || id == "music" || id == "scripts" {
                pods[idx].majorGroupId = "major_right_bottom"
            } else {
                pods[idx].majorGroupId = nil
            }
        }
    }

    public func startInteractiveOnboarding(clearAllPods: Bool = false) {
        cancelOnboardingRehearsal()
        // State that the guide is unfinished, not merely unstarted. The store
        // saves the pods below, and without this key the launch migration
        // reads "pods exist, no completion flag" as a pre-guide upgrade and
        // marks the guide complete — so quitting halfway through the walkthrough
        // made it disappear on the next launch.
        hasCompletedOnboarding = false
        userPodsSnapshotBeforeRehearsal = nil
        userDynamicFlagBeforeRehearsal = nil
        isUsingTemporaryDemoSandbox = false
        onboardingDidCreateStack = false
        onboardingDidCreatePage = false
        onboardingDidSwitchPage = false
        onboardingBreathingHoveredPods.removeAll()
        onboardingDidSwitchTriggerMode = false
        onboardingDidTriggerEdgeDrawer = false
        if clearAllPods {
            let enabledIds = pods.filter(\.isEnabled).map(\.id)
            for i in pods.indices {
                pods[i].isEnabled = false
                pods[i].majorGroupId = nil
                pods[i].pageIndex = 0
            }
            for id in enabledIds {
                onPodEnabledChanged?(id, false)
            }
            leftRailPage = 0
            rightRailPage = 0
        } else {
            let hasLeftEnabled = pods.contains(where: { $0.edge == .left && $0.isEnabled })
            let hasRightEnabled = pods.contains(where: { $0.edge == .right && $0.isEnabled })
            if !hasLeftEnabled || !hasRightEnabled {
                pods = PurahWorkspaceStore.defaultPods()
                autoLayoutAll()
                for pod in pods where pod.isEnabled {
                    onPodEnabledChanged?(pod.id, true)
                }
            } else {
                let hasManualGroups = userDefaults.bool(forKey: "purah.didSeedMajorGroups.left") || userDefaults.bool(forKey: "purah.didSeedMajorGroups.right")
                if !hasManualGroups && pods.allSatisfy({ $0.majorGroupId == nil }) {
                    applyDefaultStackGroups()
                }
            }
        }
        onboardingStep = .feelTheEdge
        onboardingActiveGrammarSubstep = "positionResize"
        isOnboardingGuideActive = true
        isRehearsingBreathingInSculptor = true
        onboardingGateState = .idle
        onboardingGateProgress = 0.0
        onboardingGateCurrentValue = 0
        onboardingGateTargetValue = (edgeTriggerMode == .hoverDwell)
            ? max(Int(activeInitialDwellSeconds * 1000), 1)
            : max(Int(activePushResistanceBarrier), 1)
        setLiveRailEditingMode(true)
        onLiveRailEditingChanged?(true)
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func completeOnboardingCoach() {
        finishOnboarding(useRecommendedLayout: false)
    }

    public func selectOnboardingStep(_ step: OnboardingGuideStep) {
        cancelOnboardingRehearsal()
        onboardingStep = step
        switch step {
        case .feelTheEdge:
            dismissActiveDrawer()
            onboardingDidTriggerEdgeDrawer = false
            onboardingGateState = .idle
            onboardingGateProgress = 0.0
            onboardingGateCurrentValue = 0
            onboardingGateTargetValue = (edgeTriggerMode == .hoverDwell)
                ? max(Int(activeInitialDwellSeconds * 1000), 1)
                : max(Int(activePushResistanceBarrier), 1)
            if !pods.contains(where: \.isEnabled) {
                pods = PurahWorkspaceStore.defaultPods()
                autoLayoutAll()
                for pod in pods where pod.isEnabled {
                    onPodEnabledChanged?(pod.id, true)
                }
            }
            normalizePageRanges(for: .left)
            normalizePageRanges(for: .right)
            isRehearsingBreathingInSculptor = true
        case .pickOrCustomRig:
            isRehearsingBreathingInSculptor = false
        case .coreGrammar:
            onboardingActiveGrammarSubstep = "positionResize"
            isRehearsingBreathingInSculptor = false
            normalizePageRanges(for: .left)
            normalizePageRanges(for: .right)
        case .appContextSwitch:
            isRehearsingBreathingInSculptor = false
        case .permissions:
            // The last step asks for macOS permissions, which arrive as a sheet
            // over whatever has focus. Retract anything open and stop the
            // breathing rehearsal so the panel is the only thing on screen.
            dismissActiveDrawer()
            isRehearsingBreathingInSculptor = false
        }
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()
    }

    public func applyOnboardingRigPreset(_ mode: OnboardingRigPreset) {
        let previousEnabled = Dictionary(uniqueKeysWithValues: pods.map { ($0.id, $0.isEnabled) })
        switch mode {
        case .starter:
            let leftIds = ["notes", "clipboard"]
            let rightIds = ["todo", "music", "ai"]
            for idx in pods.indices {
                let id = pods[idx].id
                if let lPos = leftIds.firstIndex(of: id) {
                    pods[idx].isEnabled = true
                    pods[idx].edge = .left
                    pods[idx].majorGroupId = nil
                    pods[idx].pageIndex = 0
                    pods[idx].range.start = Double(lPos) * 0.34 + 0.14
                    pods[idx].range.length = 0.28
                } else if let rPos = rightIds.firstIndex(of: id) {
                    pods[idx].isEnabled = true
                    pods[idx].edge = .right
                    pods[idx].majorGroupId = nil
                    pods[idx].pageIndex = 0
                    pods[idx].range.start = Double(rPos) * 0.30 + 0.05
                    pods[idx].range.length = 0.26
                } else {
                    pods[idx].isEnabled = false
                }
            }
            autoLayoutAll()
        case .developer:
            pods = Self.defaultPods()
            autoLayoutAll()
        case .creator:
            let leftIds = ["music", "shelf", "notes"]
            let rightIds = ["calendar", "todo", "ai"]
            for idx in pods.indices {
                let id = pods[idx].id
                if let lPos = leftIds.firstIndex(of: id) {
                    pods[idx].isEnabled = true
                    pods[idx].edge = .left
                    pods[idx].majorGroupId = nil
                    pods[idx].pageIndex = 0
                    pods[idx].range.start = Double(lPos) * 0.30 + 0.04
                    pods[idx].range.length = 0.26
                } else if let rPos = rightIds.firstIndex(of: id) {
                    pods[idx].isEnabled = true
                    pods[idx].edge = .right
                    pods[idx].majorGroupId = nil
                    pods[idx].pageIndex = 0
                    pods[idx].range.start = Double(rPos) * 0.30 + 0.04
                    pods[idx].range.length = 0.26
                } else {
                    pods[idx].isEnabled = false
                }
            }
            autoLayoutAll()
        case .minimal:
            let leftIds = ["shelf"]
            let rightIds = ["ai", "notes"]
            for idx in pods.indices {
                let id = pods[idx].id
                if let lPos = leftIds.firstIndex(of: id) {
                    pods[idx].isEnabled = true
                    pods[idx].edge = .left
                    pods[idx].majorGroupId = nil
                    pods[idx].pageIndex = 0
                    pods[idx].range.start = Double(lPos) * 0.30 + 0.10
                    pods[idx].range.length = 0.28
                } else if let rPos = rightIds.firstIndex(of: id) {
                    pods[idx].isEnabled = true
                    pods[idx].edge = .right
                    pods[idx].majorGroupId = nil
                    pods[idx].pageIndex = 0
                    pods[idx].range.start = Double(rPos) * 0.32 + 0.10
                    pods[idx].range.length = 0.28
                } else {
                    pods[idx].isEnabled = false
                }
            }
            autoLayoutAll()
        case .custom:
            break
        }
        for pod in pods where previousEnabled[pod.id] != pod.isEnabled {
            onPodEnabledChanged?(pod.id, pod.isEnabled)
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func movePodInOrder(id: String, direction: Int) {
        guard let pod = pods.first(where: { $0.id == id && $0.isEnabled }) else { return }
        let railPods = pods.filter { $0.edge == pod.edge && $0.isEnabled && $0.pageIndex == pod.pageIndex }
            .sorted { $0.range.start < $1.range.start }
        guard let currentIdx = railPods.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = currentIdx + direction
        guard targetIdx >= 0 && targetIdx < railPods.count else { return }
        swapPods(id1: pod.id, id2: railPods[targetIdx].id)
    }

    public func adjustPodLength(id: String, delta: Double) {
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        let newLen = min(max(pods[idx].range.length + delta, 0.10), 0.48)
        pods[idx].range.length = newLen
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func flipPodEdge(id: String) {
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        if pods[idx].majorGroupId != nil {
            splitPodFromMajorGroup(id: id)
        }
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        let newEdge: MountEdge = (pods[idx].edge == .left) ? .right : .left
        pods[idx].edge = newEdge
        normalizePageRanges(for: .left)
        normalizePageRanges(for: .right)
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    /// Sets decomposition only when it differs from the current state, so a
    /// plugin's settings toggle is idempotent.
    public func togglePodDecomposedIfNeeded(podId: String, decomposed: Bool) {
        guard isPodDecomposed(podId) != decomposed else { return }
        togglePodDecomposedInSculptor(podId: podId)
    }

    public func togglePodDecomposedInSculptor(podId: String) {
        let current = isPodDecomposed(podId)
        let next = !current
        let provider = capabilityProvider(for: podId)
        // Clear any open drawer belonging to this pod (composite or stepped sub-item)
        // before switching modes so the rail does not flash a half-transitioned frame.
        if activeDrawerPodId == podId
            || activeDrawerItemId == podId
            || (activeDrawerItemId.map { provider?.ownsSubItemId($0, store: self) == true || $0 == PurahPluginSubItem.moreItemsID(forPod: podId) } ?? false) {
            activeDrawerPodId = nil
            activeDrawerItemId = nil
        }
        // Single polymorphic decomposition seam: every built-in and external
        // capability provider owns its own state mutation, persistence, and
        // chip auto-fitting without hardcoded podId switches in the store.
        provider?.setDecomposed(next, store: self)
        _ = triggerControlHaptic(.alignment)
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func nextOnboardingStep() {
        if let next = OnboardingGuideStep(rawValue: onboardingStep.rawValue + 1) {
            selectOnboardingStep(next)
        } else {
            finishOnboarding(useRecommendedLayout: false)
        }
    }

    public func skipCurrentOnboardingStep() {
        if let next = OnboardingGuideStep(rawValue: onboardingStep.rawValue + 1) {
            selectOnboardingStep(next)
        } else {
            finishOnboarding(useRecommendedLayout: false)
        }
    }

    public func previousOnboardingStep() {
        if let prev = OnboardingGuideStep(rawValue: onboardingStep.rawValue - 1) {
            selectOnboardingStep(prev)
        }
    }

    public func skipAllOnboardingAndLoadDefaults() {
        finishOnboarding(useRecommendedLayout: true)
    }

    public func finishOnboarding(useRecommendedLayout: Bool = false) {
        cancelOnboardingRehearsal()
        if useRecommendedLayout || !pods.contains(where: \.isEnabled) {
            pods = PurahWorkspaceStore.defaultPods()
            autoLayoutAll()
        }
        hasCompletedOnboarding = true
        isOnboardingGuideActive = false
        setLiveRailEditingMode(false)
        savePersistentState()
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()
    }

    public func rehearseMountSamplePods() {
        mountPod(id: "vitals", to: .left)
        mountPod(id: "shelf", to: .left)
        mountPod(id: "calendar", to: .right)
        mountPod(id: "scripts", to: .right)
        normalizePageRanges(for: .left)
        normalizePageRanges(for: .right)
        _ = triggerControlHaptic(.alignment)
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()
    }

    public func rehearseStackMerge() {
        saveUserLayoutSnapshotIfNeeded()
        isRehearsingBreathingInSculptor = false
        var leftPods = pods.filter { $0.edge == .left && $0.isEnabled }
        if leftPods.count < 2 {
            mountPod(id: "vitals", to: .left)
            mountPod(id: "shelf", to: .left)
            normalizePageRanges(for: .left)
            leftPods = pods.filter { $0.edge == .left && $0.isEnabled }
        }
        if leftPods.count >= 2 {
            addPodToMajorGroup(podId: leftPods[1].id, targetPodId: leftPods[0].id)
        }
        onboardingDidCreateStack = true
        _ = triggerControlHaptic(.alignment)
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()

        onboardingRehearsalTask?.cancel()
        onboardingRehearsalTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                self.restoreUserLayoutSnapshotIfNeeded()
            }
        }
    }

    public func rehearsePaginationFlip() {
        saveUserLayoutSnapshotIfNeeded()
        isRehearsingBreathingInSculptor = false
        var rightPods = pods.filter { $0.edge == .right && $0.isEnabled }
        if rightPods.count < 2 {
            mountPod(id: "calendar", to: .right)
            mountPod(id: "scripts", to: .right)
            normalizePageRanges(for: .right)
            rightPods = pods.filter { $0.edge == .right && $0.isEnabled }
        }
        if let last = rightPods.last {
            setPodPage(id: last.id, pageIndex: 1)
        }
        isRightTopPortalRevealed = true
        isRightBottomPortalRevealed = true
        setRailPage(1, for: .right)
        onboardingDidCreatePage = true
        onboardingDidSwitchPage = true
        _ = triggerControlHaptic(.levelChange)
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()

        onboardingRehearsalTask?.cancel()
        onboardingRehearsalTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                self.setRailPage(0, for: .right)
                self.restoreUserLayoutSnapshotIfNeeded()
            }
        }
    }
}
