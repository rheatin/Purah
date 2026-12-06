// Sources/PurahCore/Store/PurahWorkspaceStore.swift
import Foundation
import AppKit
import SwiftUI
import Observation

public enum DrawerWidthMode: String, Codable, CaseIterable, Sendable {
    case fixed = "fixed"
    case adaptive = "adaptive"
    
    public var displayName: String {
        switch self {
        case .fixed: return "Fixed"
        case .adaptive: return "Adaptive"
        }
    }

    @MainActor
    public var localizedDisplayName: String {
        switch self {
        case .fixed: return "drawer.width.fixed".localized
        case .adaptive: return "drawer.width.adaptive".localized
        }
    }
}

public enum OnboardingGuideStep: Int, CaseIterable, Codable, Sendable, Identifiable {
    case feelTheEdge = 0          // Act 1: 边缘唤醒破冰 (Hover Dwell vs Push Force + Dual Meter)
    case pickOrCustomRig = 1      // Act 2: 预设与位置调整 (Presets + 3-Column Position & Height Workbench)
    case coreGrammar = 2          // Act 3: 五大空间内功 (Position & Height, Decompose, Stack, Pages, Breathing)
    case appContextSwitch = 3     // Act 4: App 智能场景调度 (App-Aware Context Profiles)
    case permissions = 4          // Act 5: 按需连接系统权限 (Connect Permissions)

    public var id: Int { rawValue }

    // Compatibility aliases
    public static var mountPods: OnboardingGuideStep { .feelTheEdge }
    public static var antiTouchCalibration: OnboardingGuideStep { .feelTheEdge }
    public static var decomposeDemo: OnboardingGuideStep { .coreGrammar }
    public static var stackDemo: OnboardingGuideStep { .coreGrammar }
    public static var pageDemo: OnboardingGuideStep { .coreGrammar }
    public static var breathingDemo: OnboardingGuideStep { .coreGrammar }
    public static var firstPod: OnboardingGuideStep { .feelTheEdge }
    public static var edgeUse: OnboardingGuideStep { .feelTheEdge }
    public static var stack: OnboardingGuideStep { .coreGrammar }
    public static var handAndPermissions: OnboardingGuideStep { .permissions }

    public var badge: String { "STEP \(rawValue + 1) / 5" }

    public var shortTitle: String {
        switch self {
        case .feelTheEdge: return "1. 边缘唤醒"
        case .pickOrCustomRig: return "2. 预设与位置调整"
        case .coreGrammar: return "3. 进阶空间技巧"
        case .appContextSwitch: return "4. App 智能场景"
        case .permissions: return "5. 权限连接"
        }
    }

    public var title: String {
        switch self {
        case .feelTheEdge: return "触碰屏幕边缘，唤醒你的第一个抽屉"
        case .pickOrCustomRig: return "选择预设方案，或自由调整每个插件位置"
        case .coreGrammar: return "解锁 5 项高效空间技巧：位置 · 分解 · 堆叠 · 翻页 · 呼吸"
        case .appContextSwitch: return "随前台 App 自动切换工作台场景"
        case .permissions: return "按需连接系统权限"
        }
    }

    public var subtitle: String {
        switch self {
        case .feelTheEdge:
            return "将鼠标移到屏幕最左或最右侧的彩色轨道条上，感受『贴边即开、移开即收、空白区 100% 穿透』，并通过下方 Meter 微调手感。"
        case .pickOrCustomRig:
            return "直接选用推荐布局，或展开下方三栏工作台调整每个插件的『上下位置顺序』『高矮比例』与『左右归属』。"
        case .coreGrammar:
            return "轨道有多长，弹出的抽屉就有多高。点击下方 5 张卡片，在两侧轨道实时体验 Purah 的空间折纸技巧！"
        case .appContextSwitch:
            return "写代码想要终端和 AI，查资料想要暂存架和便签？预览不同软件的自动变身效果（安全沙盒预览，不会覆盖你在第 2 步调好的布局）。"
        case .permissions:
            return "仅根据你当前启用的模块列出对应权限。每项独立点击授权，跳过也不影响其余功能。"
        }
    }

    public var icon: String {
        switch self {
        case .feelTheEdge: return "sparkles.rectangle.stack.fill"
        case .pickOrCustomRig: return "arrow.up.and.down.and.sparkles"
        case .coreGrammar: return "square.grid.2x2.fill"
        case .appContextSwitch: return "macwindow.on.rectangle"
        case .permissions: return "lock.shield.fill"
        }
    }
}

public enum OnboardingRigPreset: String, CaseIterable, Identifiable, Sendable {
    case starter = "starter"
    case developer = "developer"
    case creator = "creator"
    case minimal = "minimal"
    case custom = "custom"

    public var id: String { rawValue }

    @MainActor
    public var title: String {
        switch self {
        case .starter: return "onboarding.preset.starter.title".localized
        case .developer: return "onboarding.preset.developer.title".localized
        case .creator: return "onboarding.preset.creator.title".localized
        case .minimal: return "onboarding.preset.minimal.title".localized
        case .custom: return "onboarding.preset.custom.title".localized
        }
    }

    @MainActor
    public var subtitle: String {
        switch self {
        case .starter: return "onboarding.preset.starter.subtitle".localized
        case .developer: return "onboarding.preset.developer.subtitle".localized
        case .creator: return "onboarding.preset.creator.subtitle".localized
        case .minimal: return "onboarding.preset.minimal.subtitle".localized
        case .custom: return "onboarding.preset.custom.subtitle".localized
        }
    }

    public var icon: String {
        switch self {
        case .starter: return "sparkles"
        case .developer: return "star.circle.fill"
        case .creator: return "paintbrush.pointed.fill"
        case .minimal: return "leaf.fill"
        case .custom: return "slider.vertical.3"
        }
    }
}

@Observable
@MainActor
public final class PurahWorkspaceStore {
    public var pods: [SlotPod] = [] {
        didSet { invalidateLayoutCache() }
    }
    public var activeDrawerPodId: String? = nil {
        didSet {
            // A held profile switch waits for exactly this: the drawer closing.
            if activeDrawerPodId == nil { flushPendingProfileSwitchIfIdle() }
        }
    }
    public var activeDrawerItemId: String? = nil {
        didSet {
            if activeDrawerItemId == nil { flushPendingProfileSwitchIfIdle() }
        }
    }
    public var activePodId: String? {
        get { activeDrawerPodId }
        set { activeDrawerPodId = newValue }
    }
    public var hoveredPodId: String? = nil
    @ObservationIgnored private var pendingHoverPodId: String? = nil
    /// Test-only opt-in to exercise the production Frame-0 -> Frame-1 `DispatchQueue.main.async`
    /// drawer activation path even when `Self.isTestingEnvironment` is true.
    @ObservationIgnored public var forcesAsyncFrameSplitForTesting: Bool = false
    public var isDrawerPinned: Bool = false
    @ObservationIgnored private var pinnedRevision: UInt64 = 0
    public var pinnedDrawerItemIds: Set<String> = [] {
        didSet { pinnedRevision &+= 1 }
    }
    public var isDraggingFromDrawer: Bool = false
    public var isDynamicBreathingEnabled: Bool = true {
        didSet { invalidateLayoutCache() }
    }
    @ObservationIgnored
    public var onToast: ((String, String?) -> Void)? = nil
    @ObservationIgnored
    public var onAlertToast: ((String, String?) -> Void)? = nil
    @ObservationIgnored
    public var onAlertSound: ((String) -> Void)? = nil

    public var isOnboardingGuideActive: Bool = false
    public var onboardingStep: OnboardingGuideStep = .feelTheEdge
    public var onboardingActiveGrammarSubstep: String = "positionResize"
    public var isRehearsingBreathingInSculptor: Bool = false {
        didSet { invalidateLayoutCache() }
    }
    @ObservationIgnored private var onboardingRehearsalTask: Task<Void, Never>? = nil
    @ObservationIgnored private var userPodsSnapshotBeforeRehearsal: [SlotPod]? = nil
    @ObservationIgnored private var userDynamicFlagBeforeRehearsal: Bool? = nil
    public var isUsingTemporaryDemoSandbox: Bool = false
    public var isInteractionSettingsTelemetryActive: Bool = false
    public var isGateTelemetryTrackingEnabled: Bool {
        (isOnboardingGuideActive && onboardingStep == .feelTheEdge) || isInteractionSettingsTelemetryActive
    }
    public var isOnboardingGuideShowingAmbientRail: Bool {
        isOnboardingGuideActive && onboardingStep == .feelTheEdge
    }

    public var onboardingDidCreateStack: Bool = false
    public var onboardingDidCreatePage: Bool = false
    public var onboardingDidSwitchPage: Bool = false
    public var onboardingBreathingHoveredPods: Set<String> = []
    public var onboardingDidSwitchTriggerMode: Bool = false
    public var onboardingDidTriggerEdgeDrawer: Bool = false

    public enum OnboardingGateTelemetryState: String, Sendable {
        case idle
        case dwelling
        case pushing
        case suppressedFling
        case opened
    }

    public var onboardingGateState: OnboardingGateTelemetryState = .idle
    public var onboardingGateProgress: Double = 0.0
    public var onboardingGateCurrentValue: Int = 0
    public var onboardingGateTargetValue: Int = 150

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

    public var railWidth: Double {
        Double(railBarWidth)
    }

    public func setDynamicBreathingEnabled(_ enabled: Bool) {
        isDynamicBreathingEnabled = enabled
        if isOnboardingGuideActive {
            onboardingDidCreateStack = true
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public var leftRailPage: Int = 0 {
        didSet { invalidateLayoutCache() }
    }
    public var rightRailPage: Int = 0 {
        didSet { invalidateLayoutCache() }
    }
    public var isLeftTopPortalRevealed: Bool = false
    public var isLeftBottomPortalRevealed: Bool = false
    public var isRightTopPortalRevealed: Bool = false
    public var isRightBottomPortalRevealed: Bool = false
    public var isRailsFrozen: Bool = false
    public var isLiveRailEditingMode: Bool = false {
        didSet { invalidateLayoutCache() }
    }
    public var externalDraggedPodId: String? = nil
    public var externalDragScreenLocation: CGPoint? = nil
    public var externalDragTargetEdge: MountEdge? = nil
    public var externalDragTargetPodId: String? = nil
    public var hotKeyShortcut: HotKeyShortcut = .defaultShortcut
    public var sculptorHotKeyShortcut: HotKeyShortcut = .defaultSculptorShortcut
    public var activePreviewScreenFrame: CGRect? = nil
    /// An open in-drawer dropdown can extend past its drawer card. While it
    /// does, that transient panel is part of the interactive hit region too.
    public var activeDropdownScreenFrame: CGRect? = nil
    /// A themed right-click menu lives in its own floating panel, outside the
    /// rail window. The edge monitor has to count it as interactive for the
    /// same reason it counts an open dropdown.
    public var activeContextMenuScreenFrame: CGRect? = nil
    /// Non-SwiftUI callback invoked by `dismissActiveDrawer()` so a floating
    /// `PurahContextMenuController` panel closes in lockstep with its drawer.
    public var onDismissContextMenu: (@MainActor () -> Void)? = nil

    @ObservationIgnored
    public var onDismissPreviewPanel: (@MainActor () -> Void)? = nil

    @ObservationIgnored
    public var onLiveRailEditingChanged: (@MainActor (Bool) -> Void)?

    @ObservationIgnored
    private var lastKnownTotalHeight: [MountEdge: Double] = [:]

    /// Overrides the screen height the layout maths assume.
    ///
    /// `availableScreenHeight` reads `NSScreen`, so every capacity and
    /// minimum-length calculation depends on the machine the code runs on. A
    /// CI runner's virtual display is around 681pt tall where a laptop is
    /// 900+, which moves default pods from comfortably fitting to overflowing
    /// — the same assertions passed locally and failed in CI for no reason in
    /// the product. Tests that care about layout set this so the arithmetic is
    /// the same everywhere; the app leaves it nil and reads the real screen.
    @ObservationIgnored
    public var overriddenScreenHeight: CGFloat?

    public func setLiveRailEditingMode(_ enabled: Bool) {
        guard isLiveRailEditingMode != enabled else { return }
        if enabled {
            dismissActiveDrawer()
        } else {
            externalDraggedPodId = nil
            externalDragScreenLocation = nil
            externalDragTargetEdge = nil
            externalDragTargetPodId = nil
            if isOnboardingGuideActive {
                // Leaving the sculptor pauses the guide; it does not finish it.
                // Esc is the obvious way out of editing mode, so treating that
                // as "the person read all five steps" lost the guide for good.
                isOnboardingGuideActive = false
                cancelOnboardingRehearsal()
            }
        }
        isLiveRailEditingMode = enabled
        invalidateLayoutCache()
        if !enabled {
            savePersistentState()
            // A switch held back while the user was sculpting lands here, once
            // the edits it interrupted have been written back.
            flushPendingProfileSwitchIfIdle()
        }
        onLiveRailEditingChanged?(enabled)
        onWindowsRebuildNeeded?()
    }

    public func toggleLiveRailEditingMode() {
        setLiveRailEditingMode(!isLiveRailEditingMode)
    }

    public func updateExternalPodDrag(
        podId: String,
        screenPoint: CGPoint,
        screenFrame: CGRect,
        leftStripWidth: CGFloat = 215,
        rightStripWidth: CGFloat = 215
    ) {
        externalDraggedPodId = podId
        externalDragScreenLocation = screenPoint

        let targetEdge: MountEdge?
        if screenPoint.x <= screenFrame.minX + leftStripWidth {
            targetEdge = .left
        } else if screenPoint.x >= screenFrame.maxX - rightStripWidth {
            targetEdge = .right
        } else {
            targetEdge = nil
        }

        if let edge = targetEdge {
            let railY = Double(screenFrame.maxY - screenPoint.y)
            let items = resolvedPhysicalLayout(for: edge, totalHeight: Double(screenFrame.height))
            let matchedItem = items.first { item in
                guard item.pod.id != podId else { return false }
                let minY = item.drawerStartY + 6.0
                let maxY = item.drawerStartY + item.drawerSpanH - 6.0
                return maxY > minY && railY >= minY && railY <= maxY
            }
            if externalDragTargetPodId != matchedItem?.pod.id && matchedItem != nil {
                triggerControlHaptic(.levelChange)
            }
            externalDragTargetEdge = edge
            externalDragTargetPodId = matchedItem?.pod.id
        } else {
            externalDragTargetEdge = nil
            externalDragTargetPodId = nil
        }
    }

    public func commitExternalPodDrag(podId: String, screenFrame: CGRect) {
        defer {
            externalDraggedPodId = nil
            externalDragScreenLocation = nil
            externalDragTargetEdge = nil
            externalDragTargetPodId = nil
        }
        guard let targetEdge = externalDragTargetEdge else { return }
        let targetPodId = externalDragTargetPodId

        if targetPodId != nil {
            userDefaults.set(true, forKey: "purah.didSeedMajorGroups.\(targetEdge.rawValue)")
        }

        if let existingPod = pods.first(where: { $0.id == podId }) {
            if existingPod.isEnabled && existingPod.edge != targetEdge {
                splitPodFromMajorGroup(id: podId)
            }
            if !existingPod.isEnabled || existingPod.edge != targetEdge {
                mountPod(id: podId, to: targetEdge)
            }
        }

        if let targetPodId = targetPodId, targetPodId != podId {
            addPodToMajorGroup(podId: podId, targetPodId: targetPodId)
            triggerControlHaptic(.levelChange)
        } else {
            triggerControlHaptic(.alignment)
        }

        if !isDynamicBreathingEnabled {
            let screenH = max(Double(availableScreenHeight(for: targetEdge)), 600.0)
            let pages = paginatedPods(for: targetEdge, totalHeight: screenH)
            if pages.count > 1 {
                setRailPage(pages.count - 1, for: targetEdge)
                DiagnosticLogger.shared.warn("Store", "Page overflow toast triggered for edge=\(targetEdge)")
                onCapacityWarningToast?("layout.toast.pageOverflow".localized)
            }
        }
    }

    public func mountPod(id: String, to edge: MountEdge, announce: Bool = true) {
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        pods[idx].edge = edge
        pods[idx].pageIndex = max(0, currentRailPage(for: edge))
        if !pods[idx].isEnabled {
            togglePodEnabled(id: id)
        } else {
            invalidateLayoutCache()
            savePersistentState()
            onWindowsRebuildNeeded?()
        }
    }

    public func unmountPod(id: String) {
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        if pods[idx].majorGroupId != nil {
            splitPodFromMajorGroup(id: id)
        }
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        pods[idx].isEnabled = false
        let ownsDrawer = activeDrawerPodId == id
            || activeDrawerItemId == id
            || activeDrawerItemId.flatMap { self.pod(forItemId: $0)?.id } == id
            || pendingHoverPodId == id
        if ownsDrawer {
            dismissActiveDrawer()
        }
        normalizePageRanges(for: pods[idx].edge)
        invalidateLayoutCache()
        savePersistentState()
        onPodEnabledChanged?(id, false)
        onWindowsRebuildNeeded?()
    }

    public func isPagePortalRevealed(for edge: MountEdge, isTop: Bool) -> Bool {
        switch (edge, isTop) {
        case (.left, true): return isLeftTopPortalRevealed
        case (.left, false): return isLeftBottomPortalRevealed
        case (.right, true): return isRightTopPortalRevealed
        case (.right, false): return isRightBottomPortalRevealed
        }
    }

    public func updatePagePortalProximity(edge: MountEdge?, isNearTop: Bool, isNearBottom: Bool) {
        let leftTop = (edge == .left && isNearTop)
        let leftBottom = (edge == .left && isNearBottom)
        let rightTop = (edge == .right && isNearTop)
        let rightBottom = (edge == .right && isNearBottom)
        if isLeftTopPortalRevealed != leftTop { isLeftTopPortalRevealed = leftTop }
        if isLeftBottomPortalRevealed != leftBottom { isLeftBottomPortalRevealed = leftBottom }
        if isRightTopPortalRevealed != rightTop { isRightTopPortalRevealed = rightTop }
        if isRightBottomPortalRevealed != rightBottom { isRightBottomPortalRevealed = rightBottom }
    }

    public func currentRailPage(for edge: MountEdge) -> Int {
        edge == .left ? leftRailPage : rightRailPage
    }

    @ObservationIgnored private var isSettingPodPage: Bool = false

    public func setRailPage(_ page: Int, for edge: MountEdge) {
        let clamped = max(page, 0)
        if edge == .left {
            leftRailPage = clamped
        } else {
            rightRailPage = clamped
        }
        if isOnboardingGuideActive && !isSettingPodPage {
            onboardingDidSwitchPage = true
        }
        DiagnosticLogger.shared.info("Store", "Rail page switched: edge=\(edge), page=\(clamped)")
        invalidateLayoutCache()
    }

    public func setPodPage(id: String, pageIndex: Int) {
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        let clamped = max(0, pageIndex)
        let edge = pods[idx].edge
        if pods[idx].pageIndex != clamped {
            splitPodFromMajorGroup(id: id)
            userDefaults.set(true, forKey: "purah.didSeedMajorGroups.\(edge.rawValue)")
        }
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        pods[idx].pageIndex = clamped
        if isOnboardingGuideActive && clamped >= 1 {
            onboardingDidCreatePage = true
        }
        let screenH = max(Double(availableScreenHeight(for: edge)), 600.0)
        let minPt = Double(minimumDrawerHeight(for: id))
        pods[idx].range.length = max(minPt / screenH, 0.10)
        normalizePageRanges(for: edge)
        isSettingPodPage = true
        setRailPage(clamped, for: edge)
        isSettingPodPage = false
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func normalizePageRanges(for edge: MountEdge) {
        let enabledIndices = pods.indices.filter { pods[$0].edge == edge && pods[$0].isEnabled }
        let groupedByPage = Dictionary(grouping: enabledIndices, by: { max(0, pods[$0].pageIndex) })
        let pageCount = groupedByPage.count
        let safeStart = pageCount > 1 ? (48.0 / 900.0) : 0.02
        let safeTotalSpan = pageCount > 1 ? ((900.0 - 96.0) / 900.0) : 0.94
        let gap = 8.0 / 900.0
        for (_, pagePodIndices) in groupedByPage {
            let sortedIndices = pagePodIndices.sorted { pods[$0].range.start < pods[$1].range.start }
            guard !sortedIndices.isEmpty else { continue }
            let totalGaps = Double(max(sortedIndices.count - 1, 0)) * gap
            let usableSpan = max(safeTotalSpan - totalGaps, Double(sortedIndices.count) * 0.08)
            let avgShare = usableSpan / Double(sortedIndices.count)
            let weights = sortedIndices.map { idx in
                let curLen = pods[idx].range.length
                let effectiveLen = (sortedIndices.count >= 2 && curLen > avgShare * 1.6) ? avgShare : curLen
                return max(effectiveLen, pods[idx].minLength, 0.08)
            }
            let weightSum = max(weights.reduce(0.0, +), 0.0001)
            var curStart = safeStart
            for (offset, idx) in sortedIndices.enumerated() {
                let len = max(usableSpan * (weights[offset] / weightSum), pods[idx].minLength)
                pods[idx].range = NormalizedRange(
                    start: min(curStart, 0.95),
                    length: min(len, max(0.98 - curStart, pods[idx].minLength))
                )
                curStart += len + gap
            }
        }
    }

    public func canMergePodWithNext(id: String) -> Bool {
        guard let currentPod = pods.first(where: { $0.id == id && $0.isEnabled }) else { return false }
        let edgePods = pods.filter {
            $0.edge == currentPod.edge
                && $0.isEnabled
                && max(0, $0.pageIndex) == max(0, currentPod.pageIndex)
        }
            .sorted { $0.range.start < $1.range.start }
        guard let idx = edgePods.firstIndex(where: { $0.id == id }),
              idx < edgePods.count - 1 else { return false }
        let nextPod = edgePods[idx + 1]
        if let g1 = currentPod.majorGroupId, let g2 = nextPod.majorGroupId, g1 == g2 {
            return false
        }
        let currentGroupCount: Int = {
            guard let g1 = currentPod.majorGroupId else { return 1 }
            return edgePods.filter { $0.majorGroupId == g1 }.count
        }()
        let nextGroupCount: Int = {
            guard let g2 = nextPod.majorGroupId else { return 1 }
            return edgePods.filter { $0.majorGroupId == g2 }.count
        }()
        return (currentGroupCount + nextGroupCount) <= 32
    }

    public func mergePodWithNext(id: String) {
        guard canMergePodWithNext(id: id),
              let currentPod = pods.first(where: { $0.id == id && $0.isEnabled }) else { return }
        let edge = currentPod.edge
        let edgePods = pods.filter {
            $0.edge == edge
                && $0.isEnabled
                && max(0, $0.pageIndex) == max(0, currentPod.pageIndex)
        }
            .sorted { $0.range.start < $1.range.start }
        guard let edgeIdx = edgePods.firstIndex(where: { $0.id == id }),
              edgeIdx < edgePods.count - 1 else { return }
        let nextPod = edgePods[edgeIdx + 1]

        let groupId = currentPod.majorGroupId ?? nextPod.majorGroupId ?? "major_\(edge.rawValue)_\(UUID().uuidString.prefix(4))"
        if let nextGroup = nextPod.majorGroupId, currentPod.majorGroupId != nil {
            for i in pods.indices where pods[i].edge == edge && pods[i].majorGroupId == nextGroup {
                pods[i].majorGroupId = groupId
            }
        }
        if let curIdx = pods.firstIndex(where: { $0.id == currentPod.id }) {
            pods[curIdx].majorGroupId = groupId
        }
        if let nxtIdx = pods.firstIndex(where: { $0.id == nextPod.id }) {
            pods[nxtIdx].majorGroupId = groupId
        }
        if isOnboardingGuideActive {
            onboardingDidCreateStack = true
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func splitPodFromMajorGroup(id: String) {
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }
        let edge = pods[idx].edge
        let oldGroupId = pods[idx].majorGroupId
        pods[idx].majorGroupId = nil

        if let oldGroupId = oldGroupId {
            let remainingIndices = pods.indices.filter {
                pods[$0].edge == edge && pods[$0].isEnabled && pods[$0].majorGroupId == oldGroupId
            }
            if remainingIndices.count < 2 {
                for remIdx in remainingIndices {
                    pods[remIdx].majorGroupId = nil
                }
            }
        }
        userDefaults.set(true, forKey: "purah.didSeedMajorGroups.\(edge.rawValue)")
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func detachPodFromMajorGroup(id: String, targetCenterY: Double, totalHeight: Double) {
        guard let initialIdx = pods.firstIndex(where: { $0.id == id }) else { return }
        let edge = pods[initialIdx].edge
        let oldGroupId = pods[initialIdx].majorGroupId
        let originalGroupStart: Double? = {
            guard let gid = oldGroupId else { return nil }
            return pods.filter { $0.edge == edge && $0.isEnabled && $0.majorGroupId == gid }
                .map(\.range.start)
                .min()
        }()

        splitPodFromMajorGroup(id: id)
        guard let idx = pods.firstIndex(where: { $0.id == id }) else { return }

        let safeTotalH = max(totalHeight, 400.0)
        let podLength = pods[idx].range.length
        var newStart = min(
            max((targetCenterY / safeTotalH) - (podLength * 0.5), 0.02),
            max(0.96 - podLength, 0.02)
        )

        if let oldGroupId = oldGroupId {
            let remainingIndices = pods.indices.filter {
                pods[$0].edge == edge && pods[$0].isEnabled && pods[$0].majorGroupId == oldGroupId
            }.sorted { pods[$0].range.start < pods[$1].range.start }

            if remainingIndices.count >= 2 {
                let subGap = 0.004
                var curStart = originalGroupStart ?? pods[remainingIndices[0]].range.start
                for remIdx in remainingIndices {
                    pods[remIdx].range.start = curStart
                    curStart += pods[remIdx].range.length + subGap
                }
                let groupStart = pods[remainingIndices[0]].range.start
                let groupEnd = curStart - subGap
                let groupMid = (groupStart + groupEnd) * 0.5
                if newStart >= groupStart - 0.01 && newStart <= groupEnd + 0.01 {
                    if (targetCenterY / safeTotalH) < groupMid {
                        newStart = max(groupStart - podLength - 0.02, 0.02)
                    } else {
                        newStart = min(groupEnd + 0.02, max(0.96 - podLength, 0.02))
                    }
                }
                if (targetCenterY / safeTotalH) < groupMid && (newStart + podLength + 0.01) > groupStart {
                    var shiftedStart = min(newStart + podLength + 0.015, max(0.94 - (groupEnd - groupStart), 0.04))
                    for remIdx in remainingIndices {
                        pods[remIdx].range.start = shiftedStart
                        shiftedStart += pods[remIdx].range.length + subGap
                    }
                }
            }
        }

        pods[idx].range.start = newStart
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func moveMajorGroup(groupId: String, on edge: MountEdge, newStartRatio: Double) {
        let groupIndices = pods.indices.filter {
            pods[$0].isEnabled && pods[$0].edge == edge && pods[$0].majorGroupId == groupId
        }.sorted { pods[$0].range.start < pods[$1].range.start }
        guard !groupIndices.isEmpty else { return }

        let subGap = 0.004
        let totalSpan = groupIndices.reduce(0.0) { $0 + pods[$1].range.length }
            + Double(max(groupIndices.count - 1, 0)) * subGap
        let clampedStart = min(max(newStartRatio, 0.02), max(0.96 - totalSpan, 0.02))

        var curStart = clampedStart
        for idx in groupIndices {
            pods[idx].range.start = curStart
            curStart += pods[idx].range.length + subGap
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func addPodToMajorGroup(podId: String, groupPodId: String) {
        addPodToMajorGroup(podId: podId, targetPodId: groupPodId)
    }

    public func addPodToMajorGroup(podId: String, targetPodId: String) {
        guard podId != targetPodId,
              let srcIdx = pods.firstIndex(where: { $0.id == podId && $0.isEnabled }),
              let dstIdx = pods.firstIndex(where: { $0.id == targetPodId && $0.isEnabled }) else { return }
        let edge = pods[dstIdx].edge
        guard pods[srcIdx].edge == edge else { return }
        guard max(0, pods[srcIdx].pageIndex) == max(0, pods[dstIdx].pageIndex) else { return }

        let oldSrcGroup = pods[srcIdx].majorGroupId
        let targetGroupId = pods[dstIdx].majorGroupId ?? "major_\(edge.rawValue)_\(UUID().uuidString.prefix(4))"

        pods[dstIdx].majorGroupId = targetGroupId
        pods[srcIdx].majorGroupId = targetGroupId
        userDefaults.set(true, forKey: "purah.didSeedMajorGroups.\(edge.rawValue)")

        if let oldSrcGroup = oldSrcGroup, oldSrcGroup != targetGroupId {
            let remainingOldIndices = pods.indices.filter {
                pods[$0].edge == edge && pods[$0].isEnabled && pods[$0].majorGroupId == oldSrcGroup
            }
            if remainingOldIndices.count < 2 {
                for remIdx in remainingOldIndices {
                    pods[remIdx].majorGroupId = nil
                }
            }
        }

        // Reorder enabled pods on this edge so podId sits immediately adjacent to targetPodId's group
        var orderedIds = pods.filter { $0.edge == edge && $0.isEnabled }
            .sorted { $0.range.start < $1.range.start }
            .map(\.id)
        orderedIds.removeAll { $0 == podId }

        if let lastGroupMemberIdx = orderedIds.lastIndex(where: { memberId in
            guard let p = pods.first(where: { $0.id == memberId }) else { return false }
            return p.majorGroupId == targetGroupId
        }) {
            orderedIds.insert(podId, at: lastGroupMemberIdx + 1)
        } else {
            orderedIds.append(podId)
        }

        let gap = 0.015
        let totalGaps = Double(max(orderedIds.count - 1, 0)) * gap
        let usableSpan = max(0.94 - totalGaps, Double(orderedIds.count) * 0.05)
        let weights = orderedIds.map { id -> Double in
            guard let p = pods.first(where: { $0.id == id }) else { return 0.1 }
            return max(p.range.length, 0.05)
        }
        let weightSum = max(weights.reduce(0.0, +), 0.0001)
        let scale = weightSum > usableSpan ? (usableSpan / weightSum) : 1.0
        var curStart = 0.02
        for (offset, id) in orderedIds.enumerated() {
            if let pIdx = pods.firstIndex(where: { $0.id == id }) {
                let len = max(weights[offset] * scale, 0.04)
                pods[pIdx].range.start = curStart
                pods[pIdx].range.length = len
                curStart += len + gap
            }
        }

        if isOnboardingGuideActive {
            onboardingDidCreateStack = true
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func unstackMajorGroup(groupId: String, on edge: MountEdge? = nil) {
        var matchedAny = false
        for i in pods.indices where pods[i].majorGroupId == groupId && (edge == nil || pods[i].edge == edge) {
            pods[i].majorGroupId = nil
            matchedAny = true
        }
        if !matchedAny, let edge = edge {
            for i in pods.indices where pods[i].edge == edge {
                pods[i].majorGroupId = nil
            }
        }
        if let edge = edge {
            userDefaults.set(true, forKey: "purah.didSeedMajorGroups.\(edge.rawValue)")
        } else {
            userDefaults.set(true, forKey: "purah.didSeedMajorGroups.left")
            userDefaults.set(true, forKey: "purah.didSeedMajorGroups.right")
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func resizeMajorGroup(groupId: String, on edge: MountEdge? = nil, newTotalSpanRatio: Double) {
        let groupIndices = pods.indices.filter {
            pods[$0].isEnabled && pods[$0].majorGroupId == groupId && (edge == nil || pods[$0].edge == edge)
        }.sorted { pods[$0].range.start < pods[$1].range.start }
        guard !groupIndices.isEmpty else { return }

        let currentLengths = groupIndices.map { max(pods[$0].range.length, 0.02) }
        let currentTotalRatio = max(currentLengths.reduce(0.0, +), 0.04)
        let minClusterRatio = max(Double(groupIndices.count) * 0.035, 0.10)
        let firstStart = pods[groupIndices[0]].range.start
        let maxClusterRatio = max(0.96 - firstStart, minClusterRatio)
        let clampedTotalRatio = min(max(newTotalSpanRatio, minClusterRatio), maxClusterRatio)
        let scale = clampedTotalRatio / currentTotalRatio
        let subGap = 0.004

        var curStart = firstStart
        for idx in groupIndices {
            let newLen = max(pods[idx].range.length * scale, 0.035)
            pods[idx].range.start = curStart
            pods[idx].range.length = newLen
            pods[idx].minLength = min(pods[idx].minLength, 0.04)
            curStart += newLen + subGap
        }

        invalidateLayoutCache()
        scheduleSavePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func resizeMajorGroup(groupId: String, on edge: MountEdge, deltaRatio: Double) {
        let groupIndices = pods.indices.filter {
            pods[$0].isEnabled && pods[$0].edge == edge && pods[$0].majorGroupId == groupId
        }
        guard !groupIndices.isEmpty else { return }
        let currentTotalRatio = groupIndices.reduce(0.0) { $0 + max(pods[$1].range.length, 0.02) }
        resizeMajorGroup(groupId: groupId, on: edge, newTotalSpanRatio: currentTotalRatio + deltaRatio)
    }

    public func resizeSubPodInMajorGroup(podId: String, on edge: MountEdge, deltaRatio: Double) {
        guard let targetIdx = pods.firstIndex(where: { $0.id == podId && $0.isEnabled && $0.edge == edge }) else { return }
        let minSubRatio = 0.03
        guard let groupId = pods[targetIdx].majorGroupId else {
            let newLen = min(max(pods[targetIdx].range.length + deltaRatio, minSubRatio), 0.85)
            pods[targetIdx].range.length = newLen
            pods[targetIdx].minLength = min(pods[targetIdx].minLength, minSubRatio)
            invalidateLayoutCache()
            scheduleSavePersistentState()
            onWindowsRebuildNeeded?()
            return
        }

        let groupIndices = pods.indices.filter {
            pods[$0].isEnabled && pods[$0].edge == edge && pods[$0].majorGroupId == groupId
        }.sorted { pods[$0].range.start < pods[$1].range.start }

        guard let k = groupIndices.firstIndex(of: targetIdx) else { return }

        if k < groupIndices.count - 1 {
            let curIdx = groupIndices[k]
            let nextIdx = groupIndices[k + 1]
            let curLen = max(pods[curIdx].range.length, minSubRatio)
            let nextLen = max(pods[nextIdx].range.length, minSubRatio)
            let pairSum = curLen + nextLen
            let newCurLen = min(max(curLen + deltaRatio, minSubRatio), max(pairSum - minSubRatio, minSubRatio))
            let newNextLen = max(pairSum - newCurLen, minSubRatio)
            pods[curIdx].range.length = newCurLen
            pods[curIdx].minLength = min(pods[curIdx].minLength, minSubRatio)
            pods[nextIdx].range.length = newNextLen
            pods[nextIdx].minLength = min(pods[nextIdx].minLength, minSubRatio)
        } else {
            let curIdx = groupIndices[k]
            let curLen = max(pods[curIdx].range.length, minSubRatio)
            let newCurLen = min(max(curLen + deltaRatio, minSubRatio), 0.85)
            pods[curIdx].range.length = newCurLen
            pods[curIdx].minLength = min(pods[curIdx].minLength, minSubRatio)
        }

        let subGap = 0.004
        var curStart = pods[groupIndices[0]].range.start
        for idx in groupIndices {
            pods[idx].range.start = curStart
            curStart += pods[idx].range.length + subGap
        }

        invalidateLayoutCache()
        scheduleSavePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func resizeSubPodInMajorGroup(podId: String, on edge: MountEdge, newSubSpanRatio: Double) {
        guard let targetIdx = pods.firstIndex(where: { $0.id == podId && $0.isEnabled && $0.edge == edge }) else { return }
        let currentRatio = max(pods[targetIdx].range.length, 0.03)
        resizeSubPodInMajorGroup(podId: podId, on: edge, deltaRatio: newSubSpanRatio - currentRatio)
    }

    public func autoStackMajorPods(for edge: MountEdge) {
        for i in pods.indices where pods[i].edge == edge {
            pods[i].majorGroupId = nil
        }
        let pages = Dictionary(grouping: pods.indices.filter { pods[$0].edge == edge && pods[$0].isEnabled },
                               by: { max(0, pods[$0].pageIndex) })
        var groupCounter = 0
        for pageIndex in pages.keys.sorted() {
            let rawIndices = pages[pageIndex] ?? []
            let enabledIndices = rawIndices.sorted { pods[$0].range.start < pods[$1].range.start }
            guard enabledIndices.count >= 2 else { continue }
            var i = 0
            while i + 1 < enabledIndices.count {
                let gid = "major_\(edge.rawValue)_\(pageIndex)_\(groupCounter)"
                if enabledIndices.count - i == 3 {
                    pods[enabledIndices[i]].majorGroupId = gid
                    pods[enabledIndices[i + 1]].majorGroupId = gid
                    pods[enabledIndices[i + 2]].majorGroupId = gid
                    i += 3
                } else {
                    pods[enabledIndices[i]].majorGroupId = gid
                    pods[enabledIndices[i + 1]].majorGroupId = gid
                    i += 2
                }
                groupCounter += 1
            }
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func resetMajorGroups(for edge: MountEdge) {
        for i in pods.indices where pods[i].edge == edge {
            pods[i].majorGroupId = nil
        }
        userDefaults.set(true, forKey: "purah.didSeedMajorGroups.\(edge.rawValue)")
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func stackAllPodsIntoSingleMajorGroup(for edge: MountEdge) {
        let pages = Dictionary(grouping: pods.indices.filter { pods[$0].edge == edge },
                               by: { max(0, pods[$0].pageIndex) })
        for (pageIndex, indices) in pages {
            // Page 0 keeps the historical `major_<edge>_all` id; later pages
            // get a page-suffixed id so a stack can never span pages.
            let groupId = pageIndex == 0
                ? "major_\(edge.rawValue)_all"
                : "major_\(edge.rawValue)_all_\(pageIndex)"
            for i in indices {
                pods[i].majorGroupId = pods[i].isEnabled ? groupId : nil
            }
        }
        userDefaults.set(true, forKey: "purah.didSeedMajorGroups.\(edge.rawValue)")
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func clusterPods(_ pods: [SlotPod]) -> [[SlotPod]] {
        var clusters: [[SlotPod]] = []
        for pod in pods {
            if let gid = pod.majorGroupId {
                if let last = clusters.last, last.first?.majorGroupId == gid {
                    clusters[clusters.count - 1].append(pod)
                } else {
                    clusters.append([pod])
                }
            } else {
                clusters.append([pod])
            }
        }
        return clusters
    }

    public func majorPodClusters(for edge: MountEdge) -> [[SlotPod]] {
        let railPods = pods.filter { $0.edge == edge && $0.isEnabled }
            .sorted { $0.range.start < $1.range.start }
        return clusterPods(railPods)
    }

    public func isInSharedMajorPod(podId: String) -> Bool {
        guard let pod = pods.first(where: { $0.id == podId && $0.isEnabled }) else { return false }
        if let gid = pod.majorGroupId {
            let peers = pods.filter { $0.edge == pod.edge && $0.isEnabled && $0.majorGroupId == gid }
            if peers.count >= 2 { return true }
        }
        return false
    }

    public func cycleRailPage(for edge: MountEdge, delta: Int = 1) {
        let refH = lastKnownTotalHeight[edge] ?? max(Double(availableScreenHeight(for: edge)), 600.0)
        let pages = paginatedPods(for: edge, totalHeight: refH)
        let count = max(pages.count, 1)
        guard count > 1 else {
            setRailPage(0, for: edge)
            return
        }
        let cur = currentRailPage(for: edge)
        let next = ((cur + delta) % count + count) % count
        setRailPage(next, for: edge)
    }

    @ObservationIgnored
    public var onRequestOpenPluginSettings: (@MainActor (String) -> Void)?

    public func openPluginSettings(id: String) {
        onRequestOpenPluginSettings?(id)
    }

    @ObservationIgnored
    private var capabilityProviders: [String: any PurahPodCapabilityProvider] = [:]

    @ObservationIgnored
    // `internal` rather than `private`: the persistence extension lives in
    // its own file and the store is one logical object. Still not public API.
    var _marketManager: PluginMarketManager?

    public var marketManager: PluginMarketManager {
        if let existing = _marketManager {
            return existing
        }
        let manager = PluginMarketManager(store: self, userDefaults: userDefaults)
        _marketManager = manager
        return manager
    }

    public func setMarketManager(_ manager: PluginMarketManager) {
        self._marketManager = manager
    }

    public func registerCapabilityProvider(_ provider: any PurahPodCapabilityProvider) {
        capabilityProviders[provider.podId] = provider
    }

    public func unregisterCapabilityProvider(for podId: String) {
        capabilityProviders.removeValue(forKey: podId)
    }

    public func capabilityProvider(for podId: String) -> (any PurahPodCapabilityProvider)? {
        capabilityProviders[podId]
    }

    public func toggleFreezeRails() {
        isRailsFrozen.toggle()
    }

    public func togglePinItem(id: String) {
        let isNowPinned: Bool
        if pinnedDrawerItemIds.contains(id) {
            pinnedDrawerItemIds.remove(id)
            isNowPinned = false
        } else {
            pinnedDrawerItemIds.insert(id)
            isNowPinned = true
        }
        DiagnosticLogger.shared.info("Store", "Item pin toggled: id=\(id), isPinned=\(isNowPinned)")
        invalidateLayoutCache()
    }

    public func togglePin(for id: String) {
        togglePinItem(id: id)
    }

    /// Drops a pin without toggling. Pruning a deleted sub-item needs this:
    /// `togglePinItem` would *insert* an id that is not pinned.
    public func unpinItem(id: String) {
        guard pinnedDrawerItemIds.remove(id) != nil else { return }
        invalidateLayoutCache()
    }

    public static var isTestingEnvironment: Bool {
        NSClassFromString("XCTest") != nil ||
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
        ProcessInfo.processInfo.arguments.contains(where: { $0.contains("swiftpm-testing-helper") || $0.contains("xctest") })
    }

    public func isItemPinned(id: String) -> Bool {
        pinnedDrawerItemIds.contains(id)
    }

    /// Returns true while a docked drawer activation is in flight between Frame 0
    /// (canvas pre-expansion) and Frame 1 (`DispatchQueue.main.async` setting `activeDrawerPodId`).
    public func isPendingDrawerActivation(on edge: MountEdge) -> Bool {
        guard let pendingId = pendingHoverPodId,
              activeDrawerPodId == nil,
              activeDrawerItemId == nil else {
            return false
        }
        return pods.contains { $0.id == pendingId && $0.edge == edge && $0.isEnabled }
    }

    /// Returns the effective target drawer width for a pending Frame-0 activation on `edge`.
    public func pendingActivationDrawerWidth(on edge: MountEdge) -> CGFloat? {
        guard let pendingId = pendingHoverPodId,
              activeDrawerPodId == nil,
              activeDrawerItemId == nil,
              let pod = pods.first(where: { $0.id == pendingId && $0.edge == edge && $0.isEnabled }) else {
            return nil
        }
        return effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id)
    }

    /// Returns the strict 2D AppKit window-local bounding box (resolved vertical span ±6pt catch
    /// margin × drawer width + `activeCatchCorridor`) for an in-flight Frame-0 pending drawer
    /// activation on `edge`, or `nil` when no pending activation targets that rail.
    public func pendingActivationCardFrame(
        for edge: MountEdge,
        totalHeight: Double,
        windowWidth: Double = 580.0
    ) -> CGRect? {
        guard !isRailsFrozen,
              let pendingId = pendingHoverPodId,
              activeDrawerPodId == nil,
              activeDrawerItemId == nil else {
            return nil
        }
        let layoutItems = resolvedPhysicalLayout(for: edge, totalHeight: totalHeight)
        guard let item = layoutItems.first(where: { $0.pod.id == pendingId }) else {
            return nil
        }
        let pod = item.pod
        let corridor = activeCatchCorridor
        let startY = item.isSharedMajorSubBar ? item.drawerStartY : item.startY
        let spanH = item.isSharedMajorSubBar ? item.drawerSpanH : item.spanH
        let topOfPodY = totalHeight - startY
        let bottomOfPodY = topOfPodY - spanH
        let minY = max(bottomOfPodY - 6.0, 0.0)
        let maxY = min(topOfPodY + 6.0, totalHeight)
        let drawerW = min(Double(effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id)) + corridor, windowWidth)
        let x = (edge == .right) ? (windowWidth - drawerW) : 0.0
        return CGRect(x: x, y: minY, width: drawerW, height: max(maxY - minY, 0.0))
    }

    /// Cancels an in-flight Frame-0 pending drawer activation (for a specific edge or globally).
    public func clearPendingDrawerActivation(for edge: MountEdge? = nil) {
        guard let pendingId = pendingHoverPodId else { return }
        if let edge {
            if pods.contains(where: { $0.id == pendingId && $0.edge == edge }) {
                pendingHoverPodId = nil
            }
        } else {
            pendingHoverPodId = nil
        }
    }

    public func activateDrawer(podId: String, itemId: String? = nil, openedByEdge: Bool = false) {
        DiagnosticLogger.shared.info("Store", "Drawer activated: podId=\(podId), itemId=\(itemId ?? podId)")
        if isGateTelemetryTrackingEnabled {
            onboardingDidTriggerEdgeDrawer = true
            onboardingGateState = .opened
            onboardingGateProgress = 1.0
            onboardingGateCurrentValue = onboardingGateTargetValue
        }
        if isOnboardingGuideActive && onboardingStep == .coreGrammar,
           onboardingActiveGrammarSubstep == "breathing" {
            onboardingBreathingHoveredPods.insert(podId)
        }
        // Opening the drawer is the acknowledgment. It used to be hover, which
        // was the same moment in almost every case (hovering the rail opens the
        // drawer) and cleared the alert a frame early; a click still performs
        // the tap action afterwards.
        acknowledgeAllAlerts(forPodId: podId)
        if let itemId {
            acknowledgeAlert(id: itemId)
        }

        let isAlreadyExpanded = (activeDrawerPodId != nil || activeDrawerItemId != nil)
        let targetEdge = pods.first(where: { $0.id == podId })?.edge ?? .right
        let targetItemId = itemId ?? podId
        pendingHoverPodId = podId

        // Overview ↔ chip switches inside one pod play sequenced: the current
        // drawer retracts first, then the next one springs out — the stack-like
        // collapse-then-pop feel. Hover must still be on the pod when the
        // deferred activation fires, or it is dropped.
        let previousItemId = activeDrawerItemId
        // One direction only: N+ → chip retracts first, then the chip drawer
        // springs out. Chip → N+ activates immediately (the merged state
        // already animates the sibling chips away).
        let isOverviewSwitch = previousItemId != nil
            && previousItemId != targetItemId
            && PurahPluginSubItem.isMoreItemsID(previousItemId!)
            && !PurahPluginSubItem.isMoreItemsID(targetItemId)
            && pod(forItemId: previousItemId!)?.id == podId
        if isOverviewSwitch {
            onRequestExpandCanvas?(targetEdge)
            withAnimation(.spring(response: 0.20, dampingFraction: 0.92)) {
                hoveredPodId = podId
                activeDrawerPodId = nil
                activeDrawerItemId = nil
                invalidateLayoutCache()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, self.hoveredPodId == podId || self.pendingHoverPodId == podId else { return }
                self.pendingHoverPodId = nil
                withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                    self.activeDrawerPodId = podId
                    self.activeDrawerItemId = targetItemId
                    self.invalidateLayoutCache()
                }
            }
            return
        }

        if isAlreadyExpanded || (Self.isTestingEnvironment && !forcesAsyncFrameSplitForTesting) {
            pendingHoverPodId = nil
            onRequestExpandCanvas?(targetEdge)
            withAnimation(.spring(response: 0.30, dampingFraction: 0.80, blendDuration: 0.08)) {
                activeDrawerPodId = podId
                activeDrawerItemId = targetItemId
                hoveredPodId = podId
                invalidateLayoutCache()
            }
        } else {
            // Frame 0: Expand NSPanel canvas from 28pt to 580pt WITHOUT any withAnimation transaction!
            // Do NOT mutate hoveredPodId, activeDrawerPodId, or activeDrawerItemId inside withAnimation on Frame 0!
            onRequestExpandCanvas?(targetEdge)

            // Frame 1 (~16ms): Now that NSPanel is 580pt wide and anchored at final screen coordinates:
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.pendingHoverPodId == podId else { return }
                self.pendingHoverPodId = nil
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    self.hoveredPodId = podId
                    self.activeDrawerPodId = podId
                    self.activeDrawerItemId = targetItemId
                    self.invalidateLayoutCache()
                }
            }
        }
    }

    public func dismissActiveDrawer() {
        DiagnosticLogger.shared.info("Store", "Active drawer dismissed")
        let hadActiveOrPending = (activeDrawerPodId != nil || activeDrawerItemId != nil || pendingHoverPodId != nil)
        var affectedEdges: Set<MountEdge> = []
        if let podId = activeDrawerPodId, let edge = pods.first(where: { $0.id == podId })?.edge {
            affectedEdges.insert(edge)
        }
        if let itemId = activeDrawerItemId, let edge = pod(forItemId: itemId)?.edge {
            affectedEdges.insert(edge)
        }
        if let pendingId = pendingHoverPodId, let edge = pods.first(where: { $0.id == pendingId })?.edge {
            affectedEdges.insert(edge)
        }

        onDismissPreviewPanel?()
        onDismissContextMenu?()
        activePreviewScreenFrame = nil
        activeDropdownScreenFrame = nil
        activeContextMenuScreenFrame = nil
        pendingHoverPodId = nil
        activeDrawerPodId = nil
        activeDrawerItemId = nil
        hoveredPodId = nil
        if isGateTelemetryTrackingEnabled {
            onboardingGateState = .idle
            onboardingGateProgress = 0.0
            onboardingGateCurrentValue = 0
        }
        invalidateLayoutCache()

        if hadActiveOrPending {
            let targetEdge: MountEdge? = (affectedEdges.count == 1) ? affectedEdges.first : nil
            onRequestDismissCanvas?(targetEdge)
        }
    }

    public func hasPinnedItem(on edge: MountEdge) -> Bool {
        if isDrawerPinned { return true }
        for pod in pods where pod.edge == edge && pod.isEnabled {
            if isItemPinned(id: pod.id) { return true }
            if let provider = capabilityProvider(for: pod.id), provider.hasPinnedChild(store: self) {
                return true
            }
        }
        return false
    }

    public func pod(forItemId id: String) -> SlotPod? {
        if let p = pods.first(where: { $0.id == id }) {
            return p
        }
        for (podId, provider) in capabilityProviders {
            if provider.ownsSubItemId(id, store: self) {
                return pods.first(where: { $0.id == podId })
            }
        }
        return nil
    }

    public var activePod: SlotPod? {
        if let podId = activeDrawerPodId, let p = pods.first(where: { $0.id == podId }) {
            return p
        }
        if let itemId = activeDrawerItemId {
            return pod(forItemId: itemId)
        }
        return nil
    }

    // Multi-display behavior
    public var displayTargetMode: DisplayTargetMode = .followCursor

    // Edge Trigger Mode (Hover Dwell vs Push Force - Mutually Exclusive)
    public var edgeTriggerMode: EdgeTriggerMode = .hoverDwell

    // Dynamic Attention Alert Settings
    /// Legacy persisted style, read only while migrating older defaults.
    /// Rendering resolves `alertStyleOverride` plus each plugin's declaration.
    public var alertStyle: PluginAlertStyle = .breathingBeacon
    /// `nil` follows each plugin's declared edge voice.
    public var alertStyleOverride: PluginAlertStyle? = nil
    public var isAlertMasterEnabled: Bool = true
    public var alertChannels: Set<AlertChannel> = Set(AlertChannel.allCases)

    /// Per-pod channel choices. A missing key means every channel is allowed.
    public var podAlertChannels: [String: Set<AlertChannel>] = [:]

    /// Per-pod edge style. A missing key means "follow the default" — the
    /// global override, or the style the plugin itself declares.
    public var podAlertStyles: [String: PluginAlertStyle] = [:]

    /// Per-pod sound overrides. A missing key follows the default sound.
    public var podAlertSounds: [String: ToastNotificationSound] = [:]

    /// Pods whose alerts the person silenced individually.
    ///
    /// The master switch still wins: this set only records per-pod
    /// choices, so turning alerts off globally and back on restores them.
    public var disabledAlertPodIds: Set<String> = []

    public var activePluginAlertIds: Set<String> = []
    public var acknowledgedAlertIds: Set<String> = []
    public var notifiedToastEventIds: Set<String> = []
    public var announcedAlertIds: Set<String> = []
    /// The live vitals breach list is cached because it feeds `isPodAlerting`
    /// from every rail render. Assigning only on an actual change keeps a 1Hz
    /// monitor tick from invalidating every view that reads the store.
    public private(set) var liveVitalsBreaches: [(id: String, message: String)] = []

    /// A daily window during which no attention is demanded.
    ///
    /// Suppression is deliberately at the *demand* layer, not the data layer:
    /// events and vitals keep updating while quiet, they just stop pushing
    /// themselves at the user. Silencing the collection instead would leave the
    /// rail showing stale information for the first minutes after the window
    /// ends.
    ///
    /// Backing storage is separate so the persistence loader can restore it
    /// without tripping an observer and writing straight back to disk.
    package var _quietHours: QuietHours = QuietHours()

    public var quietHours: QuietHours {
        get { _quietHours }
        set {
            guard newValue != _quietHours else { return }
            _quietHours = newValue
            invalidateLayoutCache()
            savePersistentState()
        }
    }

    /// True when attention-demanding behaviour should be held back right now.
    ///
    /// Read through a function rather than the property so every call site
    /// answers the same question about the same clock, and so the tests can
    /// inject a time.
    public func isQuietNow(at date: Date = Date()) -> Bool {
        quietHours.isActive(at: date)
    }

    /// `isPodAlerting` with the quiet window applied.
    ///
    // MARK: - Context profiles

    package var _contextProfiles: ContextProfileStore = ContextProfileStore()

    public var contextProfiles: ContextProfileStore {
        get { _contextProfiles }
        set {
            guard newValue != _contextProfiles else { return }
            _contextProfiles = newValue
            savePersistentState()
        }
    }

    /// Captures the current arrangement as a profile.
    ///
    /// Reads the live layout rather than the persisted blob, so an unsaved
    /// hand-sculpt is included. `savePersistentState` is called first so the
    /// profile and the on-disk state agree.
    public func captureProfile(named name: String) -> ContextProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty
            ? _contextProfiles.uniqueName(basedOn: "profile.defaultName".localized)
            : trimmed
        return ContextProfile(
            name: finalName,
            pods: pods,
            customPodColors: customPodColors,
            pinnedDrawerItemIds: pinnedDrawerItemIds,
            externalDecomposedStates: externalDecomposedSnapshot,
            drawerWidthMode: drawerWidthMode,
            fixedDrawerWidth: fixedDrawerWidth
        )
    }

    /// Saves the current arrangement as a new profile and selects it.
    @discardableResult
    public func saveProfile(named name: String) -> ContextProfile {
        var store = _contextProfiles
        let profile = captureProfile(named: store.uniqueName(basedOn: name.trimmingCharacters(in: .whitespacesAndNewlines)))
        store.profiles.append(profile)
        store.activeProfileId = profile.id
        contextProfiles = store
        return profile
    }

    /// Overwrites an existing profile with the current arrangement.
    public func updateProfile(id: UUID) {
        guard let index = _contextProfiles.profiles.firstIndex(where: { $0.id == id }) else { return }
        var store = _contextProfiles
        let captured = captureProfile(named: store.profiles[index].name)
        // Keep the identity and creation date; only the arrangement moves.
        var updated = captured
        updated.id = store.profiles[index].id
        updated.createdAt = store.profiles[index].createdAt
        updated.updatedAt = Date()
        store.profiles[index] = updated
        store.activeProfileId = id
        contextProfiles = store
    }

    /// Applies a profile to the live layout.
    ///
    /// Pods are restored wholesale, including their heights. A pod that exists
    /// in the profile but whose plugin has since been uninstalled is still
    /// restored: `pruneOrphanedPods` owns that decision and runs at the moment
    /// it can actually tell (after registration), so dropping it here would
    /// race a plugin that is merely slow to load.
    public func applyProfile(id: UUID) {
        guard let profile = _contextProfiles.profiles.first(where: { $0.id == id }) else { return }

        // The outgoing profile is a live workspace: edits made while it was in
        // force belong to it. Flushing here — rather than waiting for a save —
        // is what keeps those edits from being written into the profile we are
        // about to switch to.
        //
        // Only when actually *leaving* it: re-applying the profile that is
        // already active is the user asking for its saved arrangement back, and
        // absorbing the current layout first would make Apply do nothing.
        if _contextProfiles.activeProfileId != id {
            flushProfileWriteBack()
        }

        isApplyingProfile = true
        defer { isApplyingProfile = false }

        pods = profile.pods
        customPodColors = profile.customPodColors
        pinnedDrawerItemIds = profile.pinnedDrawerItemIds
        restoreExternalDecomposed(profile.externalDecomposedStates)
        drawerWidthMode = profile.drawerWidthMode
        fixedDrawerWidth = profile.fixedDrawerWidth

        var store = _contextProfiles
        store.activeProfileId = id
        _contextProfiles = store

        // An open drawer belongs to a pod from the layout that was just
        // replaced. Leaving the id set would leave the rail hovering a pod that
        // the new profile may not even mount.
        if let openPodId = activeDrawerPodId,
           profile.pods.first(where: { $0.id == openPodId })?.isEnabled != true {
            activeDrawerPodId = nil
            activeDrawerItemId = nil
        }
        if let pendingId = pendingHoverPodId,
           profile.pods.first(where: { $0.id == pendingId })?.isEnabled != true {
            pendingHoverPodId = nil
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    /// Whether the live layout currently matches a profile exactly.
    ///
    /// This — not `activeProfileId` — is what decides if "Apply" has anything
    /// left to do. `activeProfileId` only records which profile was last saved
    /// or applied; the user can rearrange the rail right after, at which point
    /// applying that same profile is exactly what they want and must be
    /// possible.
    public func layoutMatches(profile: ContextProfile) -> Bool {
        pods == profile.pods
            && customPodColors == profile.customPodColors
            && pinnedDrawerItemIds == profile.pinnedDrawerItemIds
            && drawerWidthMode == profile.drawerWidthMode
            && fixedDrawerWidth == profile.fixedDrawerWidth
    }

    public func deleteProfile(id: UUID) {
        var store = _contextProfiles
        store.remove(profileId: id)
        contextProfiles = store
    }

    public func renameProfile(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = _contextProfiles.profiles.firstIndex(where: { $0.id == id }) else { return }
        // Reject a name another profile already uses; the association list and
        // the picker both key on it visually.
        guard !_contextProfiles.profiles.contains(where: { $0.id != id && $0.nameMatches(trimmed) }) else { return }
        var store = _contextProfiles
        store.profiles[index].name = trimmed
        store.profiles[index].updatedAt = Date()
        contextProfiles = store
    }

    public func assignTrigger(_ trigger: ProfileTrigger, to profileId: UUID) {
        var store = _contextProfiles
        store.triggers[trigger] = profileId
        contextProfiles = store
    }

    // MARK: - Frontmost-app profile switching

    /// Whether the frontmost app is allowed to change the active profile.
    ///
    /// A machine-level preference like quiet hours, not part of any profile: a
    /// profile describes the rails, while "switch profiles with the app you are
    /// in" describes how the person works.
    public var isAppProfileSwitchingEnabled: Bool = false

    /// A switch that arrived while the rail was busy.
    ///
    /// Replacing the layout under an open drawer makes the drawer vanish
    /// mid-read. The request is held and applied once the rail goes idle.
    @ObservationIgnored
    public private(set) var pendingProfileId: UUID?

    @ObservationIgnored
    private var isApplyingProfile = false
    @ObservationIgnored
    private var isWritingBackProfile = false

    /// True while the rail must not be rearranged: an open drawer or the live
    /// sculptor is using the layout the person is looking at right now.
    public var isRailBusy: Bool {
        activeDrawerPodId != nil || activeDrawerItemId != nil || isLiveRailEditingMode
    }

    /// Switches to a profile on behalf of a trigger.
    ///
    /// - Returns: `true` when the layout is now that profile, `false` when the
    ///   switch is waiting for the rail to go idle.
    @discardableResult
    public func switchProfile(id: UUID, deferWhileBusy: Bool = true) -> Bool {
        guard id != _contextProfiles.activeProfileId else {
            // Already there. A switch held earlier for some other profile is
            // stale now — the app that asked for it is no longer frontmost — so
            // it must not land when the drawer closes.
            pendingProfileId = nil
            return true
        }
        guard _contextProfiles.profiles.contains(where: { $0.id == id }) else { return false }
        if deferWhileBusy && isRailBusy {
            pendingProfileId = id
            return false
        }
        pendingProfileId = nil
        applyProfile(id: id)
        return true
    }

    /// Applies a switch that was held back.
    ///
    /// Called from the places the rail can become idle, so a held switch never
    /// outlives the drawer or sculptor that caused it.
    public func flushPendingProfileSwitchIfIdle() {
        guard !isApplyingProfile, let id = pendingProfileId, !isRailBusy else { return }
        pendingProfileId = nil
        applyProfile(id: id)
    }

    public func setDefaultProfile(id: UUID?) {
        var store = _contextProfiles
        guard store.defaultProfileId != id else { return }
        if let id, !store.profiles.contains(where: { $0.id == id }) { return }
        store.defaultProfileId = id
        contextProfiles = store
    }

    /// Adds an app to a profile's whitelist.
    ///
    /// An app belongs to at most one profile, so this moves it when a different
    /// profile had already claimed it.
    public func assignApp(bundleId: String, to profileId: UUID) {
        var store = _contextProfiles
        guard store.profiles.contains(where: { $0.id == profileId }),
              store.profileId(forApp: bundleId) != profileId else { return }
        store.setAppTrigger(bundleId: bundleId, profileId: profileId)
        contextProfiles = store
    }

    public func removeAppTrigger(bundleId: String) {
        var store = _contextProfiles
        guard store.profileId(forApp: bundleId) != nil else { return }
        store.removeAppTrigger(bundleId: bundleId)
        contextProfiles = store
    }

    /// Writes the live layout back into the active profile, on the way out.
    ///
    /// The active profile is a workspace, not a frozen snapshot: the next app
    /// change replaces the whole layout, so an edit that is not written back
    /// when the profile is left is gone. It is deliberately *not* called on
    /// every save — a profile that absorbed every drag would make "Apply" a
    /// no-op and the saved arrangement unrecoverable.
    public func flushProfileWriteBack() {
        guard !isApplyingProfile, !isWritingBackProfile else { return }
        guard let id = _contextProfiles.activeProfileId,
              let index = _contextProfiles.profiles.firstIndex(where: { $0.id == id }) else { return }
        let existing = _contextProfiles.profiles[index]
        guard !layoutMatches(profile: existing) else { return }

        var captured = captureProfile(named: existing.name)
        captured.id = existing.id
        captured.createdAt = existing.createdAt
        captured.updatedAt = Date()

        var store = _contextProfiles
        store.profiles[index] = captured
        isWritingBackProfile = true
        _contextProfiles = store
        isWritingBackProfile = false

        // Written straight to disk: going through the `contextProfiles` setter
        // would call `savePersistentState`, which calls back into this method.
        if let data = try? JSONEncoder().encode(store) {
            userDefaults.set(data, forKey: "purah.contextProfiles")
        }
    }


    // Sensory Feedback Settings
    /// Backwards-compatible name for the sound channel.
    ///
    /// The old key and the Sensory card both used this property; it now reads
    /// and writes the one channel set so the two can never disagree.
    public var isToastSoundEnabled: Bool {
        get { alertChannels.contains(.sound) }
        set {
            if newValue {
                alertChannels.insert(.sound)
            } else {
                alertChannels.remove(.sound)
            }
            scheduleSavePersistentState()
        }
    }
    public var toastNotificationSound: ToastNotificationSound = .glass
    public var isTrackpadHapticsEnabled: Bool = true
    public var isDrawerPopHapticEnabled: Bool = true
    public var isControlHapticEnabled: Bool = true

    @discardableResult
    public func triggerEdgePopHaptic(isInitialOpen: Bool = true, now: Date = Date()) -> Bool {
        SensoryFeedbackService.shared.performEdgePopHaptic(
            triggerMode: edgeTriggerMode,
            enabled: isTrackpadHapticsEnabled && isDrawerPopHapticEnabled,
            isInitialOpen: isInitialOpen,
            now: now
        )
    }

    @discardableResult
    public func triggerControlHaptic(_ type: PurahHapticType = .alignment) -> Bool {
        SensoryFeedbackService.shared.performActionHaptic(
            type,
            enabled: isTrackpadHapticsEnabled && isControlHapticEnabled
        )
    }

    @discardableResult
    public func triggerToastSound() -> Bool {
        SensoryFeedbackService.shared.playToastSound(
            toastNotificationSound,
            enabled: isToastSoundEnabled
        )
    }

    @discardableResult
    public func triggerToastSound(forPodId podId: String) -> Bool {
        SensoryFeedbackService.shared.playToastSound(
            resolvedAlertSound(forPodId: podId),
            enabled: isToastSoundEnabled
        )
    }

    @discardableResult
    public func previewToastSound() -> Bool {
        _ = triggerControlHaptic(.alignment)
        return SensoryFeedbackService.shared.playToastSound(
            toastNotificationSound,
            enabled: true
        )
    }

    /// Alert bookkeeping is keyed by item id and never persisted, so without a
    /// bound these sets grow for every event the user has ever acknowledged
    /// during a session. They are pruned once they exceed this many entries.
    private static let alertIDRetentionLimit = 256

    /// Drops acknowledgements and toast receipts that no longer refer to
    /// anything live: departed calendar events, removed pods, and the fixed
    /// set of vitals metric ids are the only ids worth keeping.
    public func pruneStaleAlertIDs(force: Bool = false) {
        guard force
            || acknowledgedAlertIds.count > Self.alertIDRetentionLimit
            || notifiedToastEventIds.count > Self.alertIDRetentionLimit else { return }
        let liveEventIDs = Set(_calendarEvents.map(\.id))
        let podIDs = Set(pods.map(\.id))
        func isLive(_ id: String) -> Bool {
            liveEventIDs.contains(id) || podIDs.contains(id) || id.hasPrefix("vitals-")
        }
        acknowledgedAlertIds = acknowledgedAlertIds.filter(isLive)
        notifiedToastEventIds = notifiedToastEventIds.filter(isLive)
    }

    public func acknowledgeAlert(id: String) {
        acknowledgedAlertIds.insert(id)
        pruneStaleAlertIDs()
    }

    public func isAlertAcknowledged(id: String) -> Bool {
        acknowledgedAlertIds.contains(id)
    }

    public func resetAlertAcknowledgment(id: String) {
        acknowledgedAlertIds.remove(id)
    }

    public func setPluginAlert(id: String, isAlerting: Bool) {
        if isAlerting {
            activePluginAlertIds.insert(id)
            acknowledgedAlertIds.remove(id)
            // Acknowledging before the next monitor tick consumes the old
            // edge. A new trigger is a new edge and must be deliverable.
            notifiedToastEventIds.remove(id)
        } else {
            activePluginAlertIds.remove(id)
        }
    }

    public func triggerAlert(id: String) {
        setPluginAlert(id: id, isAlerting: true)
    }

    public func isAlertEnabled(forPodId podId: String) -> Bool {
        isAlertMasterEnabled && !disabledAlertPodIds.contains(podId)
    }

    public func isAlertChannelEnabled(_ channel: AlertChannel) -> Bool {
        isAlertMasterEnabled && alertChannels.contains(channel)
    }

    public func allowedChannels(forPodId podId: String) -> Set<AlertChannel> {
        podAlertChannels[podId] ?? Set(AlertChannel.allCases)
    }

    public func isAlertChannelEnabled(_ channel: AlertChannel, forPodId podId: String) -> Bool {
        isAlertEnabled(forPodId: podId)
            && alertChannels.contains(channel)
            && allowedChannels(forPodId: podId).contains(channel)
    }

    public func setAlertChannel(_ channel: AlertChannel, isEnabled: Bool, forPodId podId: String) {
        var channels = allowedChannels(forPodId: podId)
        if isEnabled {
            channels.insert(channel)
        } else {
            channels.remove(channel)
        }
        podAlertChannels[podId] = channels
        scheduleSavePersistentState()
    }

    public func setAlertEnabled(_ enabled: Bool, forPodId podId: String) {
        let wasDisabled = disabledAlertPodIds.contains(podId)
        if enabled {
            if allowedChannels(forPodId: podId).isEmpty {
                podAlertChannels[podId] = Set(AlertChannel.allCases)
            }
            disabledAlertPodIds.remove(podId)
            // An event that arrived while the pod was silenced must not replay
            // the moment the switch is turned back on.
            if wasDisabled {
                acknowledgeAllAlerts(forPodId: podId)
            }
        } else {
            disabledAlertPodIds.insert(podId)
            acknowledgeAllAlerts(forPodId: podId)
        }
        scheduleSavePersistentState()
    }

    /// The raw alarm state, before the person's presentation choices.
    private func hasActiveAlertEvent(podId: String) -> Bool {
        if activePluginAlertIds.contains(podId) && !isAlertAcknowledged(id: podId) {
            return true
        }
        if podId == "calendar" {
            // The window is the person's setting. A hardcoded 15 minutes lit
            // the rail for an event the drawer did not consider imminent.
            if !calendarAlertEvents(now: Date()).isEmpty {
                return true
            }
        }
        if podId == "vitals" {
            if !vitalsAlertBreaches().isEmpty {
                return true
            }
        }
        return false
    }

    public func isPodAlerting(podId: String) -> Bool {
        hasActiveAlertEvent(podId: podId)
            && isAlertChannelEnabled(.railEffect, forPodId: podId)
    }

    /// True when any enabled pod on either rail currently demands attention.
    ///
    /// Reading through `isPodAlerting` keeps this in sync with plugin alerts,
    /// calendar events, vitals thresholds, and the shared acknowledgment set.
    public var isAnyRailAlerting: Bool {
        return pods.contains { $0.isEnabled && isPodAlerting(podId: $0.id) }
    }

    public func isAnyRailAlerting(on edge: MountEdge) -> Bool {
        pods.contains { $0.isEnabled && $0.edge == edge && isPodAlerting(podId: $0.id) }
    }

    public func acknowledgeAllAlerts(forPodId podId: String) {
        var acknowledgedIDs: Set<String> = []
        if podId == "calendar" {
            acknowledgedIDs.insert(podId)
            for event in _calendarEvents where (event.isOngoing || event.isImminent(leadTime: calendarAlertLeadTime)) {
                acknowledgedIDs.insert(event.id)
            }
        } else if podId == "vitals" {
            // Only the metrics breaching right now. Acknowledging the pod used to
            // store every metric id plus a pod-level receipt, so a metric that
            // started an hour later stayed silent for the rest of the session.
            // Each metric's receipt ends with that metric, in
            // `clearExpiredAcknowledgment`.
            acknowledgedIDs.formUnion(vitalsRawBreaches().map(\.id))
        } else {
            acknowledgedIDs.insert(podId)
        }
        acknowledgedAlertIds.formUnion(acknowledgedIDs)
        // Acknowledgment means the person saw the alert. If the monitor has
        // not ticked yet, consume it now so it cannot arrive a frame later.
        notifiedToastEventIds.formUnion(acknowledgedIDs)
    }

    /// Returns the set of page indices (0..<pages.count) on `edge` that contain at least one alerting pod.
    public func alertingPageIndices(for edge: MountEdge, totalHeight: Double) -> Set<Int> {
        let pages = paginatedPods(for: edge, totalHeight: totalHeight)
        var result: Set<Int> = []
        for (pIdx, pagePods) in pages.enumerated() {
            if pagePods.contains(where: { isPodAlerting(podId: $0.id) }) {
                result.insert(pIdx)
            }
        }
        return result
    }

    /// Returns the first alerting pod on a non-current page for `edge`, if any.
    public func firstOffPageAlertingPod(for edge: MountEdge, totalHeight: Double) -> (pageIndex: Int, pod: SlotPod)? {
        let pages = paginatedPods(for: edge, totalHeight: totalHeight)
        guard pages.count > 1 else { return nil }
        let curPage = min(max(currentRailPage(for: edge), 0), pages.count - 1)
        for (pIdx, pagePods) in pages.enumerated() where pIdx != curPage {
            if let alertingPod = pagePods.first(where: { isPodAlerting(podId: $0.id) }) {
                return (pIdx, alertingPod)
            }
        }
        return nil
    }

    /// The single delivery entry point for every alert channel.
    ///
    /// Reading `isPodAlerting` must never deliver anything: it runs on every
    /// render and every layout pass. Delivery happens here, from one caller,
    /// so a new channel cannot quietly acquire a second path.
    public func deliverAlert(forPodId podId: String, id: String, message: String, icon: String? = nil) {
        deliverAlert(forPodId: podId, id: id, message: message, icon: icon, now: Date())
    }

    package func deliverAlert(
        forPodId podId: String,
        id: String,
        message: String,
        icon: String?,
        now: Date
    ) {
        guard !notifiedToastEventIds.contains(id) else { return }

        // A silenced pod consumes the event instead of holding it. Re-enabling
        // the switch must not replay something that arrived while it was off.
        guard isAlertEnabled(forPodId: podId) else {
            notifiedToastEventIds.insert(id)
            pruneStaleAlertIDs()
            return
        }

        // A toast is the most intrusive thing this app does, so quiet hours
        // suppress it outright. The id is still consumed: replaying the same
        // toast when the window ends would be a backlog dump of everything
        // that happened while the user was away.
        guard !isQuietNow(at: now) else {
            notifiedToastEventIds.insert(id)
            pruneStaleAlertIDs()
            return
        }

        notifiedToastEventIds.insert(id)
        pruneStaleAlertIDs()

        if isAlertChannelEnabled(.toast, forPodId: podId) {
            onAlertToast?(message, icon)
        }
        if isAlertChannelEnabled(.sound, forPodId: podId) {
            onAlertSound?(podId)
        }
    }

    /// The style a pod actually speaks. The order is the whole point: the
    /// person's pick for this pod, then the global default, then what the
    /// plugin declares, then the quietest style.
    ///
    /// There is deliberately no `podId`-less overload: a call site that forgot
    /// the pod would silently ignore the per-pod choice, which is the bug this
    /// parameter exists to prevent.
    public func resolvedAlertStyle(declared: PluginAlertStyle?, podId: String) -> PluginAlertStyle {
        podAlertStyles[podId] ?? alertStyleOverride ?? declared ?? .subtleGlow
    }

    /// `nil` removes the pod's own choice, so it follows the default again.
    public func setAlertStyle(_ style: PluginAlertStyle?, forPodId podId: String) {
        if let style {
            podAlertStyles[podId] = style
        } else {
            podAlertStyles.removeValue(forKey: podId)
        }
        scheduleSavePersistentState()
    }

    public func resolvedAlertSound(forPodId podId: String) -> ToastNotificationSound {
        podAlertSounds[podId] ?? toastNotificationSound
    }

    /// `nil` removes the pod's override, so it follows the default again.
    public func setAlertSound(_ sound: ToastNotificationSound?, forPodId podId: String) {
        if let sound {
            podAlertSounds[podId] = sound
        } else {
            podAlertSounds.removeValue(forKey: podId)
        }
        scheduleSavePersistentState()
    }

    /// Delivers alerts that became active since the previous tick.
    ///
    /// Event-driven alerts (an AI answer, a finished shell command) and
    /// sustained conditions (a breached vitals metric, an imminent calendar
    /// event) take the same path. Sustained danger alerts once; acknowledgment
    /// or the condition ending clears the receipt so a later re-entry alerts
    /// again.
    public func evaluateAlertDeliveries(now: Date = Date()) {
        refreshLiveVitalsBreaches()
        if isAlertAcknowledged(id: "vitals")
            || acknowledgedAlertIds.contains(where: { $0.hasPrefix("vitals-") }) {
            clearExpiredAcknowledgment()
        }

        let events = currentAlertEvents(now: now)
        let activeIDs = Set(events.map { $0.id })

        for event in events where !announcedAlertIds.contains(event.id) {
            deliverAlert(
                forPodId: event.podId,
                id: event.id,
                message: event.message,
                icon: event.icon,
                now: now
            )
        }

        notifiedToastEventIds.subtract(announcedAlertIds.subtracting(activeIDs))
        announcedAlertIds = activeIDs
    }

    /// Marks everything already active at launch as seen without delivering.
    ///
    /// A sustained condition such as low battery or an ongoing meeting is not
    /// a new edge just because the process started while it was true.
    public func primeAlertDeliveries(now: Date = Date()) {
        let activeIDs = Set(currentAlertEvents(now: now).map { $0.id })
        announcedAlertIds.formUnion(activeIDs)
        notifiedToastEventIds.formUnion(activeIDs)
    }

    private func isAlertSourceMounted(_ podId: String) -> Bool {
        pods.contains { $0.id == podId && $0.isEnabled }
    }

    private func currentAlertEvents(now: Date) -> [(podId: String, id: String, message: String, icon: String?)] {
        var events: [(podId: String, id: String, message: String, icon: String?)] = []

        for podId in activePluginAlertIds
        where isAlertSourceMounted(podId) && !isAlertAcknowledged(id: podId) {
            events.append((
                podId: podId,
                id: podId,
                message: "alert.message.generic".localized,
                icon: pods.first(where: { $0.id == podId })?.systemIcon
            ))
        }

        if isAlertSourceMounted("calendar") {
            for event in calendarAlertEvents(now: now) {
                events.append((
                    podId: "calendar",
                    id: event.id,
                    message: event.alertMessage(now: now),
                    icon: "calendar"
                ))
            }
        }

        if isAlertSourceMounted("vitals") {
            for breach in vitalsAlertBreaches() {
                events.append((
                    podId: "vitals",
                    id: breach.id,
                    message: breach.message,
                    icon: "bolt"
                ))
            }
        }

        var seen: Set<String> = []
        return events.filter { seen.insert($0.id).inserted }
    }

    private func calendarAlertEvents(now: Date) -> [CalendarEventItem] {
        _calendarEvents.filter { event in
            let isActive = (now >= event.startTime && now <= event.endTime)
                || event.isImminent(leadTime: calendarAlertLeadTime, now: now)
            return isActive && !isAlertAcknowledged(id: event.id)
        }
    }

    /// Every danger-level vitals metric, in the same order the rail shows them,
    /// before any acknowledgment is applied. `clearExpiredAcknowledgment` needs
    /// the raw set: an acknowledged breach is exactly the one whose end has to
    /// be observed so its receipt can be dropped.
    private func vitalsRawBreaches() -> [(id: String, message: String)] {
        if let metrics = _vitalsMetricsOverride {
            return computeVitalsBreaches(
                metrics: metrics,
                enabled: Set(_vitalsEnabledMetrics),
                thresholds: _vitalsThresholds
            )
        }
        return liveVitalsBreaches
    }

    private func refreshLiveVitalsBreaches() {
        let metrics = _vitalsMetricsOverride ?? HardwareVitalsService.shared.metrics
        let breaches = computeVitalsBreaches(
            metrics: metrics,
            enabled: Set(_vitalsEnabledMetrics),
            thresholds: _vitalsThresholds
        )
        guard !liveVitalsBreaches.elementsEqual(breaches, by: { $0.id == $1.id && $0.message == $1.message }) else {
            return
        }
        liveVitalsBreaches = breaches
    }

    private func computeVitalsBreaches(
        metrics: HardwareVitalsInfo,
        enabled: Set<VitalsMetricType>,
        thresholds: VitalsColorThresholds
    ) -> [(id: String, message: String)] {
        guard !enabled.isEmpty else { return [] }

        var breaches: [(id: String, message: String)] = []

        func add(_ id: String, _ message: String) {
            breaches.append((id: id, message: message))
        }

        if enabled.contains(.cpu), metrics.cpuUsage > thresholds.cpuDanger {
            add("vitals-cpu", String(format: "vitals.barCpuLabel".localized, Int(metrics.cpuUsage * 100)))
        }
        if enabled.contains(.gpu), metrics.gpuUsage > thresholds.gpuDanger {
            add("vitals-gpu", String(format: "vitals.pill.gpu".localized, Int(metrics.gpuUsage * 100)))
        }
        if enabled.contains(.ram), metrics.memoryUsage > thresholds.ramDanger {
            add("vitals-ram", String(format: "vitals.barRamLabel".localized, Int(metrics.memoryUsage * 100)))
        }
        if enabled.contains(.power) {
            let battery = Double(metrics.batteryLevel) / 100.0
            if !metrics.isCharging && battery <= thresholds.batteryLow / 2.0 {
                add("vitals-power", String(format: "vitals.pill.power".localized, metrics.batteryLevel))
            }
        }
        if enabled.contains(.disk), metrics.diskTotalGB > 0 {
            let usedRatio = (metrics.diskTotalGB - metrics.diskFreeGB) / metrics.diskTotalGB
            if usedRatio > thresholds.diskDanger {
                add("vitals-disk", String(format: "vitals.pill.disk".localized, Int(usedRatio * 100)))
            }
        }
        if enabled.contains(.network) {
            let totalMB = (metrics.networkDownSpeed + metrics.networkUpSpeed) / 1_048_576.0
            if totalMB > thresholds.networkDangerMB {
                add("vitals-network", String(
                    format: "vitals.pill.network".localized,
                    String(format: "%.1f", totalMB)
                ))
            }
        }

        return breaches
    }

    /// The breaches the person has not silenced yet.
    private func vitalsAlertBreaches() -> [(id: String, message: String)] {
        vitalsRawBreaches().filter { !isAlertAcknowledged(id: $0.id) }
    }

    /// Drops acknowledgments whose condition has ended.
    ///
    /// Acknowledging a metric lasts as long as that metric's breach, not for the
    /// whole session: the receipt is removed the moment the metric stops
    /// breaching, so the next breach of the same metric alerts again.
    private func clearExpiredAcknowledgment() {
        let breached = Set(vitalsRawBreaches().map(\.id))
        let staleMetricIDs = acknowledgedAlertIds.filter {
            $0.hasPrefix("vitals-") && !breached.contains($0)
        }
        for id in staleMetricIDs {
            acknowledgedAlertIds.remove(id)
            notifiedToastEventIds.remove(id)
        }
    }

    // Edge Trigger Intentionality Sensitivity & Calibration
    public var edgeTriggerSensitivity: EdgeTriggerSensitivity = .balanced
    public var customInitialDwellMs: Double = 80.0
    public var customExitGraceMs: Double = 180.0
    public var customCatchCorridorPt: Double = 50.0
    public var customPushForceThreshold: Double = 380.0
    public var customPushResistanceBarrier: Double = 24.0

    public var activeInitialDwellSeconds: Double {
        edgeTriggerSensitivity == .custom ? (customInitialDwellMs / 1000.0) : edgeTriggerSensitivity.initialDwellSeconds
    }

    public var activeExitGraceSeconds: Double {
        edgeTriggerSensitivity == .custom ? (customExitGraceMs / 1000.0) : edgeTriggerSensitivity.exitGraceDurationSeconds
    }

    public var activeCatchCorridor: Double {
        edgeTriggerSensitivity == .custom ? customCatchCorridorPt : edgeTriggerSensitivity.overshootCatchCorridor
    }

    public var activePushForceThreshold: Double {
        edgeTriggerSensitivity == .custom ? customPushForceThreshold : edgeTriggerSensitivity.pushForceThreshold
    }

    public var activePushResistanceBarrier: Double {
        edgeTriggerSensitivity == .custom ? customPushResistanceBarrier : edgeTriggerSensitivity.pushResistanceBarrier
    }

    public func applySensitivityPreset(_ preset: EdgeTriggerSensitivity) {
        edgeTriggerSensitivity = preset
        if preset != .custom {
            customInitialDwellMs = preset.initialDwellSeconds * 1000.0
            customExitGraceMs = preset.exitGraceDurationSeconds * 1000.0
            customCatchCorridorPt = preset.overshootCatchCorridor
            customPushForceThreshold = preset.pushForceThreshold
            customPushResistanceBarrier = preset.pushResistanceBarrier
        }
        savePersistentState()
    }

    // Internal revision tracker for observation propagation of decoupled plugin storage
    private var _pluginStorageRevision: Int = 0

    /// Every plugin-storage write bumps the observation revision; layout
    /// settings (chip caps, vitals decomposition, overflow strategy…) also
    /// change the resolved pagination/layout, so the caches must not survive
    /// the write. Keeping both in one helper means a new setting can never
    /// drift into "updates the view but serves a stale layout".
    private func bumpPluginStorageRevision() {
        _pluginStorageRevision &+= 1
        invalidateLayoutCache()
    }
    @ObservationIgnored private var _cachedVitalsDecomposed: Bool?
    @ObservationIgnored private var _cachedVitalsEnabledMetrics: [VitalsMetricType]?
    @ObservationIgnored private var _cachedVitalsThresholds: VitalsColorThresholds?
    @ObservationIgnored private var _cachedScriptsEnabledActionIds: [String]?
    @ObservationIgnored private var _cachedAIRolePresets: [AIRolePreset]?

    func primePluginSettingCaches() {
        _cachedVitalsDecomposed = nil
        _cachedVitalsEnabledMetrics = nil
        _cachedVitalsThresholds = nil
        _cachedScriptsEnabledActionIds = nil
        _cachedAIRolePresets = nil
        _ = _isVitalsDecomposed
        _ = _vitalsEnabledMetrics
        _ = _vitalsThresholds
        _ = _scriptsEnabledActionIds
        _ = _aiRolePresets
    }

    // Real-time synchronization flags and scopes
    public var isUsingRealCalendar: Bool = false
    public var isUsingRealReminders: Bool = false

    public var calendarScope: CalendarTimeScope {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            return storage.codable(forKey: "scope", as: CalendarTimeScope.self) ?? .today
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "scope")
        }
    }

    public var remindersScope: RemindersScope {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            return storage.codable(forKey: "scope", as: RemindersScope.self) ?? .allIncomplete
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "scope")
        }
    }

    public var calendarMaxRailEvents: Int {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailEvents")
            return val > 0 ? val : 4
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.set(max(newValue, 1), forKey: "maxRailEvents")
        }
    }

    public var todoMaxRailTasks: Int {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailTodos")
            return val > 0 ? val : 6
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            storage.set(max(newValue, 1), forKey: "maxRailTodos")
        }
    }

    public var clipboardMaxRailItems: Int {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailItems")
            return val > 0 ? val : 4
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: userDefaults)
            storage.set(max(newValue, 1), forKey: "maxRailItems")
        }
    }

    public var aiMaxRailRoles: Int {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailRoles")
            return val > 0 ? min(max(val, 2), 8) : 4
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.set(min(max(newValue, 2), 8), forKey: "maxRailRoles")
        }
    }

    public var isMusicWaveformAnimationEnabled: Bool {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "music", defaults: userDefaults)
            if let codableVal = storage.codable(forKey: "isWaveformAnimationEnabled", as: Bool.self) {
                return codableVal
            }
            if storage.string(forKey: "isWaveformAnimationEnabled") != nil {
                return storage.bool(forKey: "isWaveformAnimationEnabled")
            }
            return true
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "music", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "isWaveformAnimationEnabled")
        }
    }

    public var calendarOverflowStrategy: CalendarOverflowStrategy {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            return storage.codable(forKey: "overflowStrategy", as: CalendarOverflowStrategy.self) ?? .smartFold
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "overflowStrategy")
        }
    }

    public var calendarAlertLeadTime: CalendarAlertLeadTime {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            return storage.codable(forKey: "alertLeadTime", as: CalendarAlertLeadTime.self) ?? .fifteenMinutes
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "alertLeadTime")
        }
    }

    // User-configurable rail width (4px ~ 16px) and drawer extrusion settings
    public var railBarWidth: Double = 4.0
    /// Adaptive by default: a new user has never expressed a width preference,
    /// and each plugin already declares the width its content wants. Starting
    /// on `.fixed` would silently override every one of those with 290pt.
    public var drawerWidthMode: DrawerWidthMode = .adaptive
    public var fixedDrawerWidth: Double = 290.0 // Bounds: 220px ~ 330px
    public var customPodColors: [String: String] = [:]

    public func effectiveDrawerWidth(for text: String = "", baseWidth: Double = 290.0, podId: String = "") -> CGFloat {
        let resolvedPodId: String = {
            if !podId.isEmpty { return podId }
            let lower = text.lowercased()
            if let matched = pods.first(where: { lower.contains($0.id.lowercased()) || lower.contains($0.name.lowercased()) }) {
                return matched.id
            }
            return ""
        }()

        // 1. Autonomous Plugin Adaptive Width Resolution (Open-Closed Principle)
        if !resolvedPodId.isEmpty,
           let provider = capabilityProvider(for: resolvedPodId),
           let pluginAdaptiveWidth = provider.adaptiveDrawerWidth(store: self) {
            switch drawerWidthMode {
            case .fixed:
                return CGFloat(max(fixedDrawerWidth, Double(pluginAdaptiveWidth)))
            case .adaptive:
                return pluginAdaptiveWidth
            }
        }

        // 2. Base Fallback Estimation (Text length and baseline fallback)
        switch drawerWidthMode {
        case .fixed:
            return CGFloat(min(max(fixedDrawerWidth, 220.0), 330.0))
        case .adaptive:
            let charCount = text.count
            let textBonus = Double(charCount) * 5.0
            let extraOffset = max(baseWidth - 280.0, 0.0)
            let calculated = 230.0 + textBonus + extraOffset
            let clamped = min(max(calculated, 230.0 + extraOffset), 330.0)
            return CGFloat(clamped)
        }
    }

    public func minimumDrawerHeight(for podId: String) -> CGFloat {
        if let provider = capabilityProvider(for: podId) {
            return provider.minimumDrawerHeight(store: self)
        }
        return 120.0
    }

    /// The floor a pod is held at while the sculptor is open, or while it is
    /// sitting below its own minimum after being shortened on purpose.
    ///
    /// A shortened decomposed pod is a deliberate choice ("I only need a short
    /// one"), so it is not inflated back to its chips' height — but it keeps
    /// room for one whole chip plus half of the next, because a rail slot
    /// shorter than a chip cannot be grabbed at all.
    public func standaloneMinimumRailHeight(for podId: String) -> Double {
        if isPodDecomposed(podId), let provider = capabilityProvider(for: podId) {
            return max(Double(provider.decomposedPolicy(store: self).minChipHeight) * 1.5, 72.0)
        }
        return Double(minimumDrawerHeight(for: podId))
    }

    /// Turns a mode change into the room that mode needs.
    ///
    /// Decomposition is not a veil over the same pod: five roles need five
    /// chips, and a pod left at a single chip's height renders exactly one of
    /// them, whatever the "max on rail" setting says. Switching the mode on
    /// therefore resizes the pod once, the way a drag would — after that, the
    /// sculpted length is the truth again.
    public func ensurePodFitsDecomposedChips(podId: String) {
        guard isPodDecomposed(podId),
              let pod = pods.first(where: { $0.id == podId }) else { return }
        let screenH = max(Double(availableScreenHeight(for: pod.edge)), 600.0)
        let needed = Double(minimumDrawerHeight(for: podId)) / screenH
        guard pod.range.length < needed - 0.001 else { return }
        updatePodRange(
            id: podId,
            newRange: NormalizedRange(start: pod.range.start, length: needed)
        )
    }

    public func preferredDrawerHeight(for podId: String) -> CGFloat {
        let minH = minimumDrawerHeight(for: podId)
        if let pod = pods.first(where: { $0.id == podId }),
           let customPref = pod.preferredExpandedHeight,
           customPref >= Double(minH) {
            return CGFloat(customPref)
        }
        if let provider = capabilityProviders[podId] {
            return max(minH, provider.preferredDrawerHeight(store: self))
        }
        return max(minH * 1.5, 240.0)
    }

    // MARK: - Rail Capacity & Ergonomic Height Budget
    public func totalRequiredHeight(for edge: MountEdge) -> CGFloat {
        let edgePods = pods.filter { $0.edge == edge && $0.isEnabled }
        guard !edgePods.isEmpty else { return 0 }
        let gap: CGFloat = 10.0
        var total: CGFloat = CGFloat(edgePods.count - 1) * gap
        for pod in edgePods {
            total += minimumDrawerHeight(for: pod.id)
        }
        return total
    }

    public func availableScreenHeight(for edge: MountEdge) -> CGFloat {
        if let overriddenScreenHeight {
            return max(overriddenScreenHeight, 400.0)
        }
        let screens = NSScreen.screens
        let targetScreen: NSScreen? = {
            switch displayTargetMode {
            case .primaryOnly:
                return screens.first
            case .externalOnly:
                return screens.dropFirst().first ?? screens.first
            case .followCursor:
                return NSScreen.main ?? screens.first
            }
        }()
        guard let screen = targetScreen else { return 980.0 }
        return max(screen.visibleFrame.height - 30.0, 400.0)
    }

    public func capacityRatio(for edge: MountEdge) -> Double {
        let avail = availableScreenHeight(for: edge)
        guard avail > 0 else { return 0.0 }
        let required = totalRequiredHeight(for: edge)
        return Double(required / avail)
    }

    private struct BreathingCacheKey: Equatable {
        let revision: UInt64
        let height: Double
        let isDynamicBreathingEnabled: Bool
        let isSculptingRails: Bool
        let page: Int
    }

    private struct BreathingCacheEntry {
        let key: BreathingCacheKey
        let isActive: Bool
    }

    @ObservationIgnored
    private var cachedBreathingStates: [MountEdge: BreathingCacheEntry] = [:]

    public func isBreathingActive(for edge: MountEdge, totalHeight: Double? = nil) -> Bool {
        guard (!isLiveRailEditingMode || isRehearsingBreathingInSculptor) && isDynamicBreathingEnabled else { return false }
        let refH = totalHeight ?? lastKnownTotalHeight[edge] ?? max(Double(availableScreenHeight(for: edge)), 600.0)
        let isSculptingRails = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
        let curRailPage = currentRailPage(for: edge)
        let cacheKey = BreathingCacheKey(
            revision: layoutRevision,
            height: (refH * 2.0).rounded() / 2.0,
            isDynamicBreathingEnabled: isDynamicBreathingEnabled,
            isSculptingRails: isSculptingRails,
            page: curRailPage
        )
        if let cached = cachedBreathingStates[edge], cached.key == cacheKey {
            return cached.isActive
        }

        let pages = paginatedPods(for: edge, totalHeight: refH)
        guard !pages.isEmpty else {
            cachedBreathingStates[edge] = BreathingCacheEntry(key: cacheKey, isActive: false)
            return false
        }
        let curPage = min(max(curRailPage, 0), pages.count - 1)
        let pagePods = pages[curPage]
        let clusters = clusterPods(pagePods)
        let safeTop = pages.count > 1 ? 48.0 : 16.0
        let safeBottom = pages.count > 1 ? (refH - 48.0) : (refH - 16.0)
        let availableH = max(safeBottom - safeTop, 160.0)
        let clusterGap = 8.0
        let totalClusterGaps = Double(max(clusters.count - 1, 0)) * clusterGap
        let netAvailable = max(availableH - totalClusterGaps, Double(clusters.count) * 24.0)

        let clusterMinFloors: [Double] = clusters.map { cluster in
            if cluster.count == 1 {
                let pod = cluster[0]
                return Double(minimumDrawerHeight(for: pod.id))
            } else {
                let hasManualResize = isSculptingRails || cluster.contains(where: { $0.minLength <= 0.06 })
                return hasManualResize ? max(96.0, Double(cluster.count) * 24.0) : 155.0
            }
        }
        let sumMinRequired = clusterMinFloors.reduce(0.0, +)
        let active = sumMinRequired > netAvailable
        cachedBreathingStates[edge] = BreathingCacheEntry(key: cacheKey, isActive: active)
        return active
    }

    @ObservationIgnored
    public var onCapacityWarningToast: ((String) -> Void)?
    @ObservationIgnored
    public var onLocalMouseMove: (@MainActor (NSEvent) -> Void)?
    @ObservationIgnored
    public var onPodEnabledChanged: (@MainActor (String, Bool) -> Void)?
    @ObservationIgnored
    public var onWindowsRebuildNeeded: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onRequestExpandCanvas: (@MainActor (MountEdge) -> Void)?
    @ObservationIgnored
    public var onRequestDismissCanvas: (@MainActor (MountEdge?) -> Void)?
    private var lastCapacityAlertTime: Date?

    public func notifyCapacityWarningIfNeeded() {
        let now = Date()
        if !Self.isTestingEnvironment, let last = lastCapacityAlertTime, now.timeIntervalSince(last) < 6.0 {
            return
        }
        for edge in [MountEdge.left, MountEdge.right] {
            let screenH = max(Double(availableScreenHeight(for: edge)), 600.0)
            let pages = paginatedPods(for: edge, totalHeight: screenH)
            if pages.count > 1 {
                lastCapacityAlertTime = now
                DiagnosticLogger.shared.warn("Store", "Page overflow toast triggered for edge=\(edge)")
                onCapacityWarningToast?("layout.toast.pageOverflow".localized)
                return
            } else if isBreathingActive(for: edge, totalHeight: screenH) {
                lastCapacityAlertTime = now
                DiagnosticLogger.shared.info("Store", "Dynamic breathing mode toast triggered for edge=\(edge)")
                onCapacityWarningToast?("layout.toast.breathingActivated".localized)
                return
            }
        }
    }

    public func hasPinnedChild(for podId: String) -> Bool {
        capabilityProvider(for: podId)?.hasPinnedChild(store: self) ?? false
    }

    public func hasActiveOrPinnedChild(for podId: String) -> Bool {
        if let provider = capabilityProvider(for: podId) {
            return provider.hasPinnedChild(store: self) || (activeDrawerPodId == podId)
        }
        return false
    }

    public func isPodDecomposed(_ id: String) -> Bool {
        if isInSharedMajorPod(podId: id) { return false }
        return capabilityProvider(for: id)?.isDecomposed(store: self) ?? false
    }

    // MARK: - External Pod Decomposition State
    //
    // Plugins loaded through the C-ABI have no state object of their own, so
    // the composite-bar ↔ stepped-chips choice lives here, persisted by the
    // store. Built-in plugins keep their own state stores and are unaffected.
    //
    // Stored as a dictionary rather than a set of "decomposed" ids: `false`
    // (the user explicitly chose the composite bar) has to be distinguishable
    // from "never touched", or an explicit choice would be overwritten by the
    // plugin's default on the next launch.
    // Observable so toggling an external plugin between composite bar and
    // stepped chips immediately updates both PodSettingsPage and the edge rail.
    private var externalDecomposedStates: [String: Bool] = [:]
    private static let externalDecomposedKey = "purah.externalDecomposedStates"

    /// The raw map, for capturing and restoring a context profile.
    ///
    /// Exposed as a whole rather than per-id because a profile has to be able to
    /// tell "never touched" apart from "explicitly chose composite": copying
    /// only the ids it happens to know about would turn an untouched plugin into
    /// an explicitly-composite one on restore.
    package var externalDecomposedSnapshot: [String: Bool] {
        externalDecomposedStates
    }

    package func restoreExternalDecomposed(_ states: [String: Bool]) {
        externalDecomposedStates = states
        userDefaults.set(states, forKey: Self.externalDecomposedKey)
    }

    /// `nil` when the user never touched the toggle for this pod — the plugin's
    /// own default (stepped symbols exported → stepped) then applies.
    public func externalPodDecomposed(_ id: String) -> Bool? {
        externalDecomposedStates[id]
    }

    public func setExternalPodDecomposed(_ id: String, _ isDecomposed: Bool) {
        externalDecomposedStates[id] = isDecomposed
        userDefaults.set(externalDecomposedStates, forKey: Self.externalDecomposedKey)
        invalidateLayoutCache()
    }

    // Called from `loadPersistentState`, which lives in the persistence extension.
    func loadExternalDecomposedState() {
        externalDecomposedStates = (userDefaults.dictionary(forKey: Self.externalDecomposedKey)
            as? [String: Bool]) ?? [:]
    }

    public func maxVisualHeight(for podId: String, totalHeight: Double) -> Double {
        if isPodDecomposed(podId), let provider = capabilityProvider(for: podId) {
            let policy = provider.decomposedPolicy(store: self)
            let rawCount = max(provider.subItemCount(store: self), 1)
            let count = min(rawCount, max(policy.maxRailItems, 1))
            let maxVisual = Double(CGFloat(count) * policy.maxChipHeight + CGFloat(max(count - 1, 0)) * policy.spacing)
            return max(maxVisual, 36.0)
        }
        return totalHeight
    }

    /// Universal rail-slot admission check for decomposed pods. Base knows the
    /// counts (subItemCount vs policy.maxRailItems) — plugins call this before
    /// enabling an entry and reject the enable when it returns false.
    public func canEnableSubItem(for podId: String) -> Bool {
        guard isPodDecomposed(podId), let provider = capabilityProvider(for: podId) else { return true }
        let policy = provider.decomposedPolicy(store: self)
        return provider.subItemCount(store: self) < policy.maxRailItems
    }

    public func isPodExpanded(_ pod: SlotPod) -> Bool {
        if hoveredPodId == pod.id || activeDrawerPodId == pod.id || activeDrawerItemId == pod.id || isItemPinned(id: pod.id) {
            return true
        }
        if hasPinnedChild(for: pod.id) {
            return true
        }
        if let itemId = activeDrawerItemId, self.pod(forItemId: itemId)?.id == pod.id {
            return true
        }
        return false
    }

    public func shouldRenderDrawer(for item: ResolvedPodLayoutItem, in allItems: [ResolvedPodLayoutItem]) -> Bool {
        let podId = item.pod.id
        let isHoveredActive = (activeDrawerPodId == podId || activeDrawerItemId == podId || activePod?.id == podId)
        let isPinned = isItemPinned(id: podId) || hasPinnedChild(for: podId)

        guard isHoveredActive || isPinned else { return false }

        if let groupId = item.majorGroupId {
            let groupPeers = allItems.filter { $0.majorGroupId == groupId }
            if groupPeers.count > 1 {
                if let hoveredPeer = groupPeers.first(where: { peer in
                    let pid = peer.pod.id
                    return activeDrawerPodId == pid || activeDrawerItemId == pid || activePod?.id == pid
                }) {
                    return hoveredPeer.pod.id == podId
                }
                if let pinnedPeer = groupPeers.first(where: { peer in
                    let pid = peer.pod.id
                    return isItemPinned(id: pid) || hasPinnedChild(for: pid)
                }) {
                    return pinnedPeer.pod.id == podId
                }
            }
        }

        return isHoveredActive || isPinned
    }

    public func paginatedPods(for edge: MountEdge, totalHeight: Double) -> [[SlotPod]] {
        lastKnownTotalHeight[edge] = totalHeight
        let isSculpting = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
        let key = PaginationCacheKey(
            revision: layoutRevision,
            height: (totalHeight * 2.0).rounded() / 2.0,
            isDynamicBreathingEnabled: isDynamicBreathingEnabled,
            isSculptingRails: isSculpting
        )

        if let cached = cachedPaginatedPods[edge],
           cached.key == key {
            return cached.pages
        }

        let enabledPods = pods.filter { $0.edge == edge && $0.isEnabled }
        guard !enabledPods.isEmpty else {
            cachedPaginatedPods[edge] = PaginationCacheEntry(key: key, pages: [])
            return []
        }

        var allEdgePods = enabledPods
            .sorted { (max(0, $0.pageIndex), $0.range.start) < (max(0, $1.pageIndex), $1.range.start) }

        // Ensure pods sharing the same majorGroupId have the same pageIndex (using first member's pageIndex)
        var groupPageMap: [String: Int] = [:]
        for pod in allEdgePods {
            if let gid = pod.majorGroupId, groupPageMap[gid] == nil {
                groupPageMap[gid] = max(0, pod.pageIndex)
            }
        }
        for i in allEdgePods.indices {
            if let gid = allEdgePods[i].majorGroupId, let pIdx = groupPageMap[gid] {
                allEdgePods[i].pageIndex = pIdx
            }
        }
        allEdgePods.sort { (max(0, $0.pageIndex), $0.range.start) < (max(0, $1.pageIndex), $1.range.start) }

        let explicitGroups = Dictionary(grouping: allEdgePods, by: { max(0, $0.pageIndex) })
        let sortedPageKeys = explicitGroups.keys.sorted()

        let pageBudget = max(totalHeight - 96.0, 260.0)
        var pages: [[SlotPod]] = []

        for pageKey in sortedPageKeys {
            guard let rawPagePods = explicitGroups[pageKey], !rawPagePods.isEmpty else { continue }
            let pagePods = rawPagePods.sorted { $0.range.start < $1.range.start }
            let clusters = clusterPods(pagePods)

            var currentPage: [SlotPod] = []
            var currentHeight: Double = 0.0

            for cluster in clusters {
                let clusterNeeded: Double
                if !isDynamicBreathingEnabled {
                    if cluster.count >= 2 {
                        let hasManual = (isLiveRailEditingMode && !isRehearsingBreathingInSculptor) || cluster.contains(where: { $0.minLength <= 0.06 && ($0.range.length * totalHeight < Double(minimumDrawerHeight(for: $0.id)) - 1.0) })
                        clusterNeeded = hasManual ? max(96.0, Double(cluster.count) * 24.0) : max(155.0, Double(cluster.count) * 48.0)
                    } else {
                        let pod = cluster[0]
                        let isSculpting = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
                        let isShortened = pod.minLength <= 0.06 && (pod.range.length * totalHeight < Double(minimumDrawerHeight(for: pod.id)) - 1.0)
                        clusterNeeded = (isSculpting || isShortened) ? standaloneMinimumRailHeight(for: pod.id) : Double(minimumDrawerHeight(for: pod.id))
                    }
                } else {
                    if cluster.count >= 2 {
                        clusterNeeded = Double(cluster.count) * 26.0
                    } else {
                        clusterNeeded = 42.0
                    }
                }

                let addition = currentPage.isEmpty ? clusterNeeded : (clusterNeeded + 8.0)
                if !currentPage.isEmpty && (currentHeight + addition) > (pageBudget + 0.5) {
                    pages.append(currentPage)
                    currentPage = cluster
                    currentHeight = clusterNeeded
                } else {
                    currentPage.append(contentsOf: cluster)
                    currentHeight += addition
                }
            }

            if !currentPage.isEmpty {
                pages.append(currentPage)
            }
        }

        cachedPaginatedPods[edge] = PaginationCacheEntry(
            key: key,
            pages: pages
        )
        return pages
    }

    private struct PaginationCacheKey: Hashable {
        let revision: UInt64
        let height: Double
        let isDynamicBreathingEnabled: Bool
        let isSculptingRails: Bool
    }

    private struct PaginationCacheEntry {
        let key: PaginationCacheKey
        let pages: [[SlotPod]]
    }

    @ObservationIgnored
    private var cachedPaginatedPods: [MountEdge: PaginationCacheEntry] = [:]

    private struct LayoutCacheKey: Hashable {
        let revision: UInt64
        let height: Double
        let isDynamicBreathingEnabled: Bool
        /// Sculpting changes the top inset and every minimum floor, so a layout
        /// computed for one sub-mode must never be served for the other. The
        /// pagination cache already keys on this; this one did not, and the
        /// sculptor's rehearsal toggle writes the flag without invalidating.
        let isSculptingRails: Bool
        let hoveredPodId: String?
        let activePodId: String?
        let activeItemId: String?
        let pinnedRevision: UInt64
        let page: Int
    }

    private struct LayoutCacheEntry {
        let key: LayoutCacheKey
        let items: [ResolvedPodLayoutItem]
    }

    /// Monotonic revision for layout-affecting state. Package-visible so the
    /// hosting view can use it as an O(1) cache key instead of re-solving the
    /// pagination/layout on every cursor move.
    @ObservationIgnored
    package private(set) var layoutRevision: UInt64 = 0

    @ObservationIgnored
    private var cachedResolvedLayouts: [MountEdge: LayoutCacheEntry] = [:]

    public func invalidateLayoutCache() {
        layoutRevision &+= 1
        cachedResolvedLayouts.removeAll()
        cachedPaginatedPods.removeAll()
        cachedBreathingStates.removeAll()
    }

    public func recalculateLayout() {
        invalidateLayoutCache()
        onWindowsRebuildNeeded?()
    }

    private func calculateSubSpans(for cluster: [SlotPod], clusterSpan: Double, subGap: Double = 3.0) -> [Double] {
        let m = cluster.count
        guard m > 0 else { return [] }
        let totalSubGaps = Double(max(m - 1, 0)) * subGap
        let minSubFloor = min(28.0, max((clusterSpan - totalSubGaps) / Double(max(m, 1)), 18.0))
        let netSubSpan = max(clusterSpan - totalSubGaps, Double(m) * minSubFloor)
        let subWeights = cluster.map { max($0.range.length, 0.025) }
        let subWeightSum = max(subWeights.reduce(0.0, +), 0.0001)

        var subSpans: [Double] = subWeights.map { weight in
            max(netSubSpan * (weight / subWeightSum), minSubFloor)
        }
        let subSum = subSpans.reduce(0.0, +)
        if subSum > netSubSpan && subSum > 0 {
            let excess = subSum - netSubSpan
            let slackIndices = subSpans.indices.filter { subSpans[$0] > minSubFloor + 0.01 }
            let totalSlack = slackIndices.reduce(0.0) { $0 + (subSpans[$1] - minSubFloor) }
            if totalSlack >= excess && totalSlack > 0 {
                for idx in slackIndices {
                    let itemSlack = subSpans[idx] - minSubFloor
                    subSpans[idx] -= excess * (itemSlack / totalSlack)
                }
            } else {
                let s = netSubSpan / subSum
                subSpans = subSpans.map { max($0 * s, 18.0) }
            }
        }
        return subSpans
    }

    /// Hands the slack of a rail with room to spare to the pods, in proportion
    /// to the length each was sculpted at.
    ///
    /// Proportion, not an equal share: a person who sculpted one panel short
    /// wants it short. The cap is the largest span a pod can still use — a
    /// decomposed pod with a single chip cannot fill more than one chip, and
    /// stretching it further would leave the chip floating at the top of a
    /// bar-sized pod.
    private func growClustersProportionally(
        _ spans: [Double],
        maxVisuals: [Double],
        target: Double,
        frozen: [Bool]
    ) -> [Double] {
        let sum = spans.reduce(0.0, +)
        guard target > sum + 0.01, sum > 0 else { return spans }
        let growable = spans.indices.filter { !frozen[$0] && maxVisuals[$0] > spans[$0] + 0.01 }
        guard !growable.isEmpty else { return spans }
        let slack = target - sum
        let weightSum = max(growable.reduce(0.0) { $0 + max(spans[$1], 1.0) }, 0.0001)
        var grown = spans
        for idx in growable {
            let share = slack * max(spans[idx], 1.0) / weightSum
            grown[idx] += min(share, max(maxVisuals[idx] - spans[idx], 0.0))
        }
        return grown
    }

    public func resolvedPhysicalLayout(for edge: MountEdge, totalHeight: Double) -> [ResolvedPodLayoutItem] {
        lastKnownTotalHeight[edge] = totalHeight
        let curPage = currentRailPage(for: edge)
        let isSculptingRails = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
        let key = LayoutCacheKey(
            revision: layoutRevision,
            height: (totalHeight * 2.0).rounded() / 2.0,
            isDynamicBreathingEnabled: isDynamicBreathingEnabled,
            isSculptingRails: isSculptingRails,
            hoveredPodId: hoveredPodId,
            activePodId: activeDrawerPodId,
            activeItemId: activeDrawerItemId,
            pinnedRevision: pinnedRevision,
            page: curPage
        )

        if let cached = cachedResolvedLayouts[edge],
           cached.key == key {
            return cached.items
        }

        let pages = paginatedPods(for: edge, totalHeight: totalHeight)
        guard !pages.isEmpty else {
            cachedResolvedLayouts[edge] = LayoutCacheEntry(key: key, items: [])
            return []
        }

        let pageIdx = min(max(curPage, 0), pages.count - 1)
        let pagePods = pages[pageIdx]
        guard !pagePods.isEmpty else { return [] }

        let safeTop = isSculptingRails ? 72.0 : (pages.count > 1 ? 48.0 : 16.0)
        let safeBottom = pages.count > 1 ? (totalHeight - 48.0) : (totalHeight - 16.0)
        let availableH = max(safeBottom - safeTop, 160.0)

        let clusters = clusterPods(pagePods)
        guard !clusters.isEmpty else { return [] }

        var standardSpans: [Double] = []
        var clusterMaxVisuals: [Double] = []
        var clusterMinFloors: [Double] = []

        for (_, cluster) in clusters.enumerated() {
            if cluster.count == 1 {
                let pod = cluster[0]
                let isShortened = pod.minLength <= 0.06 && (pod.range.length * totalHeight < Double(minimumDrawerHeight(for: pod.id)) - 1.0)
                let minFloor = (isSculptingRails || isShortened) ? standaloneMinimumRailHeight(for: pod.id) : Double(minimumDrawerHeight(for: pod.id))
                let maxVis = maxVisualHeight(for: pod.id, totalHeight: totalHeight)
                let span = min(max(pod.range.length * totalHeight, minFloor), max(maxVis, minFloor))
                standardSpans.append(span)
                clusterMaxVisuals.append(max(maxVis, minFloor))
                clusterMinFloors.append(minFloor)
            } else {
                let subGap = 3.0
                let totalSubGaps = Double(cluster.count - 1) * subGap
                let sumSubLengths = cluster.reduce(0.0) { $0 + max($1.range.length * totalHeight, 22.0) } + totalSubGaps
                let hasManualResize = isSculptingRails || cluster.contains(where: { $0.minLength <= 0.06 && ($0.range.length * totalHeight < Double(minimumDrawerHeight(for: $0.id)) - 1.0) })
                let clusterMinFloor = hasManualResize ? max(96.0, Double(cluster.count) * 24.0) : 155.0
                let span = max(sumSubLengths, clusterMinFloor)
                standardSpans.append(span)
                let maxVis = max(cluster.reduce(0.0) { $0 + maxVisualHeight(for: $1.id, totalHeight: totalHeight) } + totalSubGaps, span)
                clusterMaxVisuals.append(maxVis)
                clusterMinFloors.append(clusterMinFloor)
            }
        }

        let clusterGap = 8.0
        let totalClusterGaps = Double(max(clusters.count - 1, 0)) * clusterGap
        let netAvailable = max(availableH - totalClusterGaps, Double(clusters.count) * 24.0)
        let sumStandard = standardSpans.reduce(0.0, +)
        let sumMinRequired = clusters.reduce(0.0) { acc, cluster in
            if cluster.count == 1 {
                return acc + Double(minimumDrawerHeight(for: cluster[0].id))
            } else {
                let hasManualResize = isSculptingRails || cluster.contains(where: { $0.minLength <= 0.06 })
                return acc + (hasManualResize ? max(96.0, Double(cluster.count) * 24.0) : 155.0)
            }
        }
        let isBreathingActiveOnPage = (!isLiveRailEditingMode || isRehearsingBreathingInSculptor) && isDynamicBreathingEnabled && sumMinRequired > netAvailable

        let clusterWeights = clusters.map { cl in cl.reduce(0.0) { $0 + max($1.range.length, 0.035) } }

        var clusterSpans = Array(repeating: 0.0, count: clusters.count)
        var clusterStartYs = Array(repeating: 0.0, count: clusters.count)

        let expandedFlags = clusters.map { cl in cl.contains(where: { isPodExpanded($0) }) }
        let expandedCount = expandedFlags.filter { $0 }.count

        var preferredExpandedSpans: [Double] = []
        for (cIdx, cluster) in clusters.enumerated() {
            if cluster.count == 1 {
                let pod = cluster[0]
                let pref = Double(preferredDrawerHeight(for: pod.id))
                preferredExpandedSpans.append(max(pref, clusterMaxVisuals[cIdx]))
            } else {
                let activeSub = cluster.first(where: { isPodExpanded($0) }) ?? cluster[0]
                let pref = Double(preferredDrawerHeight(for: activeSub.id))
                preferredExpandedSpans.append(max(pref, 180.0))
            }
        }

        let hasExpandingCluster = clusters.indices.contains(where: { idx in
            expandedFlags[idx] && preferredExpandedSpans[idx] > standardSpans[idx]
        })
        _ = hasExpandingCluster

        var idleClusterSpans: [Double] = []
        var idleClusterStartYs: [Double] = []
        let primaryHoveredId = hoveredPodId ?? activeDrawerPodId ?? activePod?.id
        var anchorIdx = 0
        if expandedCount > 0 {
            anchorIdx = clusters.indices.first(where: { idx in
                expandedFlags[idx] && clusters[idx].contains(where: { $0.id == primaryHoveredId })
            }) ?? expandedFlags.firstIndex(of: true) ?? 0
        }

        if isBreathingActiveOnPage {
            if sumStandard > netAvailable {
                let avgSlotH = netAvailable / Double(max(clusters.count, 1))
                let lockedMask = clusters.indices.map { i in
                    clusters[i].count == 1 && clusters[i][0].minLength <= 0.06 && standardSpans[i] <= avgSlotH
                }
                let lockedSum = clusters.indices.reduce(0.0) { acc, i in
                    acc + (lockedMask[i] ? standardSpans[i] : 0.0)
                }
                let scalableSum = sumStandard - lockedSum
                let remainingAvailable = max(netAvailable - lockedSum, 20.0)
                if scalableSum > remainingAvailable && scalableSum > 0 {
                    let scale = remainingAvailable / scalableSum
                    idleClusterSpans = clusters.indices.map { i in
                        if lockedMask[i] { return standardSpans[i] }
                        let floor = max(20.0, Double(clusters[i].count) * 20.0)
                        return max(standardSpans[i] * scale, floor)
                    }
                } else {
                    let scale = netAvailable / sumStandard
                    idleClusterSpans = clusters.indices.map { i in
                        let floor = max(20.0, Double(clusters[i].count) * 20.0)
                        return max(standardSpans[i] * scale, floor)
                    }
                }
            } else {
                idleClusterSpans = standardSpans
            }

            let sumIdle = idleClusterSpans.reduce(0.0, +)
            if sumIdle > 0 && abs(sumIdle - netAvailable) > 0.001 {
                let scale = netAvailable / sumIdle
                idleClusterSpans = idleClusterSpans.map { $0 * scale }
            }

            // A squeezed rail fills the whole rail from `safeTop` down: it
            // never bunches at the top and leaves the bottom half of the
            // screen empty.
            idleClusterStartYs = []
            var curY = safeTop
            for span in idleClusterSpans {
                idleClusterStartYs.append(curY)
                curY += span + clusterGap
            }

            let fullClusterSpans: [Double] = clusters.indices.map { cIdx in
                if clusters[cIdx].count == 1 {
                    let pod = clusters[cIdx][0]
                    return max(idleClusterSpans[cIdx], Double(preferredDrawerHeight(for: pod.id)))
                } else {
                    let activeSub = clusters[cIdx].first(where: { isPodExpanded($0) }) ?? clusters[cIdx][0]
                    return max(idleClusterSpans[cIdx], Double(preferredDrawerHeight(for: activeSub.id)), 180.0)
                }
            }

            if expandedCount == 0 {
                clusterSpans = idleClusterSpans
                clusterStartYs = idleClusterStartYs
            } else {
                if expandedCount == 1 {
                    let aboveCount = anchorIdx
                    let belowCount = clusters.count - 1 - anchorIdx
                    let minAboveSpace = (0..<aboveCount).reduce(0.0) { (sum: Double, idx: Int) -> Double in sum + max(18.0, Double(clusters[idx].count) * 18.0) + clusterGap }
                    let minBelowSpace = ((anchorIdx + 1)..<clusters.count).reduce(0.0) { (sum: Double, idx: Int) -> Double in sum + max(18.0, Double(clusters[idx].count) * 18.0) + clusterGap }
                    let maxSingleSpan = max(availableH - minAboveSpace - minBelowSpace, 160.0)
                    let anchorSpan = min(max(fullClusterSpans[anchorIdx], idleClusterSpans[anchorIdx]), maxSingleSpan)

                    clusterSpans[anchorIdx] = anchorSpan

                    let idleTop = idleClusterStartYs[anchorIdx]
                    let idleBottom = idleTop + idleClusterSpans[anchorIdx]
                    let idleCenter = (idleTop + idleBottom) * 0.5
                    var idealAnchorStart = idleCenter - (anchorSpan * 0.5)
                    if idealAnchorStart > idleTop { idealAnchorStart = idleTop }
                    if idealAnchorStart + anchorSpan < idleBottom { idealAnchorStart = idleBottom - anchorSpan }
                    let minAllowedAnchorStart = safeTop + minAboveSpace
                    let maxAllowedAnchorStart = max(minAllowedAnchorStart, safeBottom - anchorSpan - minBelowSpace)
                    var anchorStartY = min(max(idealAnchorStart, minAllowedAnchorStart), maxAllowedAnchorStart)

                    if clusters[anchorIdx].count >= 2,
                       let hoveredSubIdx = clusters[anchorIdx].firstIndex(where: { $0.id == primaryHoveredId }) {
                        let subGap = 3.0
                        let idleSubSpans = calculateSubSpans(for: clusters[anchorIdx], clusterSpan: idleClusterSpans[anchorIdx], subGap: subGap)
                        let expSubSpans = calculateSubSpans(for: clusters[anchorIdx], clusterSpan: anchorSpan, subGap: subGap)

                        let idleSubOffset = (0..<hoveredSubIdx).reduce(0.0) { $0 + idleSubSpans[$1] + subGap }
                        let idleSubStartY = idleTop + idleSubOffset
                        let idleSubEndY = idleSubStartY + idleSubSpans[hoveredSubIdx]

                        let expSubOffset = (0..<hoveredSubIdx).reduce(0.0) { $0 + expSubSpans[$1] + subGap }
                        let expSubSpan = expSubSpans[hoveredSubIdx]

                        let maxAnchorForHover = idleSubStartY - expSubOffset
                        let minAnchorForHover = idleSubEndY - expSubOffset - expSubSpan
                        if minAnchorForHover <= maxAnchorForHover {
                            anchorStartY = min(max(anchorStartY, minAnchorForHover), maxAnchorForHover)
                        }
                        anchorStartY = min(max(anchorStartY, minAllowedAnchorStart), maxAllowedAnchorStart)
                    }

                    clusterStartYs[anchorIdx] = anchorStartY

                    if aboveCount > 0 {
                        let aboveGaps = Double(max(aboveCount - 1, 0)) * clusterGap
                        let minAboveSum = (0..<aboveCount).reduce(0.0) { (sum: Double, idx: Int) -> Double in sum + max(18.0, Double(clusters[idx].count) * 18.0) }
                        let aboveNetSpace = max(anchorStartY - clusterGap - safeTop - aboveGaps, minAboveSum)
                        let idleAboveSum = (0..<aboveCount).reduce(0.0) { (sum: Double, idx: Int) -> Double in sum + idleClusterSpans[idx] }

                        if idleAboveSum <= aboveNetSpace {
                            let aboveSpans = (0..<aboveCount).map { idleClusterSpans[$0] }
                            var curY = safeTop
                            for i in 0..<aboveCount {
                                clusterSpans[i] = aboveSpans[i]
                                let remainingNeeded: Double = ((i + 1)..<aboveCount).reduce(0.0) { (sum: Double, idx: Int) -> Double in sum + aboveSpans[idx] + clusterGap } + aboveSpans[i]
                                let targetY = min(max(idleClusterStartYs[i], curY), anchorStartY - clusterGap - remainingNeeded)
                                clusterStartYs[i] = targetY
                                curY = targetY + aboveSpans[i] + clusterGap
                            }
                        } else {
                            let scale = aboveNetSpace / max(idleAboveSum, 0.0001)
                            var aboveSpans = (0..<aboveCount).map { i in
                                let minH = max(18.0, Double(clusters[i].count) * 18.0)
                                return max(idleClusterSpans[i] * scale, minH)
                            }
                            let currentSum = aboveSpans.reduce(0.0, +)
                            if currentSum > aboveNetSpace && currentSum > 0 {
                                let secondScale = aboveNetSpace / currentSum
                                aboveSpans = aboveSpans.map { $0 * secondScale }
                            }
                            var curY = safeTop
                            for i in 0..<aboveCount {
                                clusterSpans[i] = aboveSpans[i]
                                clusterStartYs[i] = curY
                                curY += aboveSpans[i] + clusterGap
                            }
                        }
                    }

                    if belowCount > 0 {
                        let belowStart = anchorStartY + anchorSpan + clusterGap
                        let belowIndices = Array((anchorIdx + 1)..<clusters.count)
                        let belowGaps = Double(max(belowCount - 1, 0)) * clusterGap
                        let minBelowSum = belowIndices.reduce(0.0) { (sum: Double, idx: Int) -> Double in sum + max(18.0, Double(clusters[idx].count) * 18.0) }
                        let belowNetSpace = max(safeBottom - belowStart - belowGaps, minBelowSum)
                        let idleBelowSum = belowIndices.reduce(0.0) { (sum: Double, idx: Int) -> Double in sum + idleClusterSpans[idx] }

                        if idleBelowSum <= belowNetSpace {
                            let belowSpans = belowIndices.map { idleClusterSpans[$0] }
                            var curY = belowStart
                            for (offset, cI) in belowIndices.enumerated() {
                                clusterSpans[cI] = belowSpans[offset]
                                clusterStartYs[cI] = max(idleClusterStartYs[cI], curY)
                                curY = clusterStartYs[cI] + clusterSpans[cI] + clusterGap
                            }
                        } else {
                            let scale = belowNetSpace / max(idleBelowSum, 0.0001)
                            var belowSpans = belowIndices.map { cI in
                                let minH = max(18.0, Double(clusters[cI].count) * 18.0)
                                return max(idleClusterSpans[cI] * scale, minH)
                            }
                            let currentSum = belowSpans.reduce(0.0, +)
                            if currentSum > belowNetSpace && currentSum > 0 {
                                let secondScale = belowNetSpace / currentSum
                                belowSpans = belowSpans.map { $0 * secondScale }
                            }
                            var curY = belowStart
                            for (offset, cI) in belowIndices.enumerated() {
                                clusterSpans[cI] = belowSpans[offset]
                                clusterStartYs[cI] = curY
                                curY += belowSpans[offset] + clusterGap
                            }
                        }
                    }
                } else {
                    // Several drawers are open at once, so the expanded spans
                    // have to share the rail. Each one holds its own declared
                    // floor rather than a single hardcoded 110pt: a plugin that
                    // asked for 150pt must not be clipped down to a number the
                    // solver picked for someone else. Idle neighbours stay
                    // squashable — they render no drawer at all.
                    let idleReserved = clusters.indices.filter { !expandedFlags[$0] }
                        .reduce(0.0) { $0 + max(18.0, Double(clusters[$1].count) * 18.0) }
                    let expandedBudget = max(netAvailable - idleReserved, 160.0)
                    var remainingExpandedBudget = expandedBudget
                    var otherExpandedIndices: [Int] = []

                    for idx in clusters.indices where expandedFlags[idx] {
                        if idx == anchorIdx {
                            let floor = clusterMinFloors[idx]
                            let granted = min(max(fullClusterSpans[idx], floor), expandedBudget * 0.55)
                            clusterSpans[idx] = max(granted, floor)
                            remainingExpandedBudget = max(expandedBudget - clusterSpans[idx], 90.0)
                        } else {
                            otherExpandedIndices.append(idx)
                        }
                    }
                    if !otherExpandedIndices.isEmpty {
                        let share = remainingExpandedBudget / Double(otherExpandedIndices.count)
                        for idx in otherExpandedIndices {
                            clusterSpans[idx] = max(share, clusterMinFloors[idx])
                        }
                    }
                    for idx in clusters.indices where !expandedFlags[idx] {
                        clusterSpans[idx] = max(18.0, Double(clusters[idx].count) * 18.0)
                    }
                    let minSumSpans = clusterSpans.reduce(0.0, +)
                    if minSumSpans > netAvailable && minSumSpans > 0 {
                        let scale = netAvailable / minSumSpans
                        clusterSpans = clusterSpans.map { $0 * scale }
                    } else {
                        let totalSlack = max(netAvailable - minSumSpans, 0.0)
                        let idleIndices = clusters.indices.filter { !expandedFlags[$0] }
                        if !idleIndices.isEmpty {
                            let idleWeightSum = max(idleIndices.reduce(0.0) { $0 + clusterWeights[$1] }, 0.0001)
                            for idx in idleIndices {
                                clusterSpans[idx] += totalSlack * (clusterWeights[idx] / idleWeightSum)
                            }
                        }
                    }
                    var curY = safeTop
                    for i in 0..<clusters.count {
                        clusterStartYs[i] = curY
                        curY += clusterSpans[i] + clusterGap
                    }
                }
            }
        } else {
            clusterSpans = standardSpans
            if sumStandard > netAvailable && sumStandard > 0 {
                if sumMinRequired <= netAvailable {
                    let availableExtra = max(netAvailable - sumMinRequired, 0.0)
                    let currentExtra = zip(standardSpans, clusterMinFloors).reduce(0.0) { $0 + max($1.0 - $1.1, 0.0) }
                    if currentExtra > 0 {
                        let extraScale = availableExtra / currentExtra
                        clusterSpans = zip(standardSpans, clusterMinFloors).map { std, floor in
                            floor + max(std - floor, 0.0) * extraScale
                        }
                    } else {
                        clusterSpans = clusterMinFloors
                    }
                    let currentSum = clusterSpans.reduce(0.0, +)
                    if currentSum > 0 && abs(currentSum - netAvailable) > 0.001 {
                        let scale = netAvailable / currentSum
                        clusterSpans = clusterSpans.map { $0 * scale }
                    }
                } else {
                    let scale = netAvailable / sumStandard
                    clusterSpans = standardSpans.map { $0 * scale }
                }
                var curY = safeTop
                for cIdx in 0..<clusters.count {
                    clusterStartYs[cIdx] = curY
                    curY += clusterSpans[cIdx] + clusterGap
                }
            } else if clusters.count > 1 && !isSculptingRails {
                // Room to spare: every stretch the pods do not occupy was dead
                // rail — a split-up, fragmented edge, whether the gap sat
                // between two pods or above the first one. Hand all of it to
                // the pods in proportion to the length each was sculpted at,
                // so a panel shaped short stays the short one rather than
                // becoming an equal share.
                clusterSpans = growClustersProportionally(
                    standardSpans,
                    maxVisuals: clusterMaxVisuals,
                    target: max(safeBottom - safeTop - totalClusterGaps, sumStandard),
                    // A pod shortened on purpose is a decision, not slack: it
                    // keeps the length it was given while its neighbours take
                    // the room it does not want.
                    frozen: clusters.map { cluster in
                        guard cluster.count == 1 else { return false }
                        let pod = cluster[0]
                        return pod.minLength <= 0.06
                            && pod.range.length * totalHeight < Double(minimumDrawerHeight(for: pod.id)) - 1.0
                    }
                )
                var curY = safeTop
                for cIdx in 0..<clusters.count {
                    clusterStartYs[cIdx] = curY
                    curY += clusterSpans[cIdx] + clusterGap
                }
            } else {
                var curY = safeTop
                for cIdx in 0..<clusters.count {
                    let desired = clusters[cIdx][0].range.start * totalHeight
                    let startY = max(desired, curY)
                    clusterStartYs[cIdx] = startY
                    curY = startY + clusterSpans[cIdx] + clusterGap
                }
                if let lastStart = clusterStartYs.last, let lastSpan = clusterSpans.last {
                    let overflow = (lastStart + lastSpan) - safeBottom
                    if overflow > 0 {
                        var targetBottom = safeBottom
                        for cIdx in stride(from: clusters.count - 1, through: 0, by: -1) {
                            let maxAllowed = targetBottom - clusterSpans[cIdx]
                            clusterStartYs[cIdx] = min(clusterStartYs[cIdx], maxAllowed)
                            targetBottom = clusterStartYs[cIdx] - clusterGap
                        }
                    }
                }
                for cIdx in 0..<clusters.count {
                    if cIdx == 0 {
                        clusterStartYs[cIdx] = max(clusterStartYs[cIdx], safeTop)
                    } else {
                        clusterStartYs[cIdx] = max(clusterStartYs[cIdx], clusterStartYs[cIdx - 1] + clusterSpans[cIdx - 1] + clusterGap)
                    }
                }
            }
        }

        var result: [ResolvedPodLayoutItem] = []
        for (cIdx, cluster) in clusters.enumerated() {
            let clusterY = clusterStartYs[cIdx]
            let clusterSpan = clusterSpans[cIdx]
            if cluster.count == 1 {
                result.append(
                    ResolvedPodLayoutItem(
                        pod: cluster[0],
                        startY: clusterY,
                        spanH: clusterSpan,
                        drawerStartY: clusterY,
                        drawerSpanH: clusterSpan,
                        majorGroupId: nil
                    )
                )
            } else {
                let gid = cluster.first?.majorGroupId ?? "major_\(edge.rawValue)_\(cIdx)"
                let subGap = 3.0
                var subSpans = calculateSubSpans(for: cluster, clusterSpan: clusterSpan, subGap: subGap)

                if isBreathingActiveOnPage && expandedFlags[cIdx] && cIdx == anchorIdx,
                   let hoveredSubIdx = cluster.firstIndex(where: { $0.id == primaryHoveredId }) {
                    let idleSubSpans = calculateSubSpans(for: cluster, clusterSpan: idleClusterSpans[cIdx], subGap: subGap)
                    let idleSubOffset = (0..<hoveredSubIdx).reduce(0.0) { $0 + idleSubSpans[$1] + subGap }
                    let idleSubStartY = idleClusterStartYs[cIdx] + idleSubOffset
                    let idleSubEndY = idleSubStartY + idleSubSpans[hoveredSubIdx]

                    let minFloor = 18.0
                    var curOffset = (0..<hoveredSubIdx).reduce(0.0) { $0 + subSpans[$1] + subGap }
                    let targetMaxOffset = idleSubStartY - clusterY
                    if curOffset > targetMaxOffset && hoveredSubIdx > 0 {
                        let excess = curOffset - targetMaxOffset
                        let reducible = (0..<hoveredSubIdx).reduce(0.0) { $0 + max(subSpans[$1] - minFloor, 0.0) }
                        if reducible > 0 {
                            let amountToCut = min(excess, reducible)
                            for i in 0..<hoveredSubIdx {
                                let slack = max(subSpans[i] - minFloor, 0.0)
                                subSpans[i] -= amountToCut * (slack / reducible)
                            }
                            subSpans[hoveredSubIdx] += amountToCut
                        }
                    }

                    curOffset = (0..<hoveredSubIdx).reduce(0.0) { $0 + subSpans[$1] + subGap }
                    let curSubEndY = clusterY + curOffset + subSpans[hoveredSubIdx]
                    if curSubEndY < idleSubEndY && hoveredSubIdx < cluster.count - 1 {
                        let deficit = idleSubEndY - curSubEndY
                        let succIndices = Array((hoveredSubIdx + 1)..<cluster.count)
                        let reducible = succIndices.reduce(0.0) { $0 + max(subSpans[$1] - minFloor, 0.0) }
                        if reducible > 0 {
                            let amountToCut = min(deficit, reducible)
                            for i in succIndices {
                                let slack = max(subSpans[i] - minFloor, 0.0)
                                subSpans[i] -= amountToCut * (slack / reducible)
                            }
                            subSpans[hoveredSubIdx] += amountToCut
                        }
                    }
                }

                var curSubY = clusterY
                for (subIdx, pod) in cluster.enumerated() {
                    let subSpanH = subSpans[subIdx]
                    let subStartY = curSubY
                    curSubY += subSpanH + subGap
                    result.append(
                        ResolvedPodLayoutItem(
                            pod: pod,
                            startY: subStartY,
                            spanH: subSpanH,
                            drawerStartY: clusterY,
                            drawerSpanH: clusterSpan,
                            majorGroupId: gid
                        )
                    )
                }
            }
        }

        cachedResolvedLayouts[edge] = LayoutCacheEntry(key: key, items: result)
        return result
    }

    public func activeDrawerCardFrames(for edge: MountEdge, totalHeight: Double, windowWidth: Double = 580.0) -> [CGRect] {
        guard !isRailsFrozen else { return [] }
        var frames: [CGRect] = []
        let layoutItems = resolvedPhysicalLayout(for: edge, totalHeight: totalHeight)
        let corridor = activeCatchCorridor
        // Same answer for every pod; solving it per item made each hit test
        // recompute the whole rail layout once per pod.
        let isBreathing = isBreathingActive(for: edge, totalHeight: totalHeight)

        for item in layoutItems {
            let pod = item.pod
            let isPodActive = (activeDrawerItemId == pod.id || activeDrawerPodId == pod.id)
            let isPodPinned = isItemPinned(id: pod.id)
            let hasChild = hasActiveOrPinnedChild(for: pod.id)

            // High-performance prune: Skip completely idle pods that have neither active nor pinned drawers
            guard isPodActive || isPodPinned || hasChild else { continue }

            // In Shared Major Pod mode, check if this pod is the active drawer owner in its Major Group
            if item.isSharedMajorSubBar {
                guard shouldRenderDrawer(for: item, in: layoutItems) else { continue }
                let topOfPodY = totalHeight - item.drawerStartY
                let bottomOfPodY = topOfPodY - item.drawerSpanH
                let minY = max(bottomOfPodY - 6.0, 0.0)
                let maxY = min(topOfPodY + 6.0, totalHeight)

                let drawerW = min(effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id) + corridor, windowWidth)
                let x = (edge == .right) ? (windowWidth - drawerW) : 0.0
                frames.append(CGRect(x: x, y: minY, width: drawerW, height: maxY - minY))
                continue
            }

            if isPodDecomposed(pod.id), let provider = capabilityProvider(for: pod.id), provider.subItemCount(store: self) > 0 {
                let policy = provider.decomposedPolicy(store: self)
                let rawCount = provider.subItemCount(store: self)
                let layout = policy.resolveLayout(spanHeight: CGFloat(item.spanH), rawCount: rawCount, isDynamicAccordion: isBreathing)
                let minChipH = Double(policy.minChipHeight)
                let itemH = Double(layout.itemHeight)
                let spacing = Double(layout.spacing)
                let cardH = PurahSteppedCardMetrics.cardHeight(slotHeight: itemH, minChipHeight: minChipH)

                var matchedSubItem = false
                for idx in 0..<layout.count {
                    let isSmartFoldSlot = (policy.overflowStrategy == .smartFold && rawCount > layout.maxAllowed && layout.maxAllowed >= 2 && idx == layout.count - 1)
                    let smartFoldID = PurahPluginSubItem.moreItemsID(forPod: pod.id)
                    let subId = isSmartFoldSlot ? smartFoldID : provider.subItemId(at: idx, store: self)
                    guard let subId = subId else { continue }
                    let itemActive = (activeDrawerItemId == subId)
                        || (isSmartFoldSlot && activeDrawerItemId == smartFoldID)
                    let itemPinned = isItemPinned(id: subId)
                        || (isSmartFoldSlot && isItemPinned(id: smartFoldID))

                    if itemActive || itemPinned {
                        matchedSubItem = true

                        // Merged overview state: the "+N" chip owns the pod's full
                        // span — its drawer is exactly pod-height, so the hit box
                        // must be the whole pod frame, not the chip slot.
                        let isMergedOverview = PurahPluginSubItem.isMoreItemsID(subId)

                        let frameTop: Double
                        let frameBottom: Double
                        if isMergedOverview {
                            frameTop = item.startY
                            frameBottom = item.startY + item.spanH
                        } else {
                            let itemTop = item.startY + Double(idx) * (itemH + spacing)
                            frameTop = itemTop
                            frameBottom = itemTop + cardH
                        }
                        let shift = PurahSteppedCardMetrics.verticalShift(
                            itemTop: frameTop,
                            cardHeight: isMergedOverview ? item.spanH : cardH,
                            screenHeight: totalHeight
                        )
                        let shiftedTop = frameTop - shift
                        let shiftedBottom = frameBottom - shift
                        let topOfCardY = totalHeight - shiftedTop
                        let bottomOfCardY = totalHeight - shiftedBottom
                        let minY = max(bottomOfCardY - 6.0, 0.0)
                        let maxY = min(topOfCardY + 6.0, totalHeight)

                        // A chip may draw narrower than the composite drawer;
                        // its hit box has to be the card, not the composite.
                        let steppedW = provider.steppedDrawerWidth(store: self).map(Double.init)
                            ?? effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id)
                        let drawerW = min(steppedW + corridor, windowWidth)
                        let x = (edge == .right) ? (windowWidth - drawerW) : 0.0
                        frames.append(CGRect(x: x, y: minY, width: drawerW, height: maxY - minY))
                    }
                }
                if matchedSubItem { continue }
            }

            let topOfPodY = totalHeight - item.startY
            let bottomOfPodY = topOfPodY - item.spanH
            let minY = max(bottomOfPodY - 6.0, 0.0)
            let maxY = min(topOfPodY + 6.0, totalHeight)

            let drawerW = min(effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id) + corridor, windowWidth)
            let x = (edge == .right) ? (windowWidth - drawerW) : 0.0
            frames.append(CGRect(x: x, y: minY, width: drawerW, height: maxY - minY))
        }

        return frames
    }

    public func defaultColorHex(for podId: String) -> String {
        pods.first(where: { $0.id == podId })?.defaultColorHex ?? "#00F5D4"
    }

    public func podColorHex(for podId: String) -> String {
        customPodColors[podId] ?? defaultColorHex(for: podId)
    }

    public func setPodColorHex(podId: String, hex: String) {
        customPodColors[podId] = hex
        // Debounced: a colour well reports continuously while the user drags
        // the picker, and a synchronous full encode per frame would stutter the
        // drag. The debounced save coalesces those into one write on settle.
        scheduleSavePersistentState()
    }

    // Internal backing storage for compatibility shims / default capability providers
    package var _calendarEvents: [CalendarEventItem] = PurahWorkspaceStore.defaultEvents()
    package var _todos: [TodoItem] = PurahWorkspaceStore.defaultTodos()
    package var _musicTrack: MusicTrackInfo = .empty
    package var _shelfFiles: [ShelfFileItem] = []
    package var _quickNote: NoteContent = .init()
    package var _isVitalsDecomposed: Bool {
        get {
            _ = _pluginStorageRevision
            if let cached = _cachedVitalsDecomposed { return cached }
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            let resolved: Bool
            if storage.string(forKey: "isDecomposed") != nil {
                resolved = storage.bool(forKey: "isDecomposed")
            } else if userDefaults.object(forKey: "purah.vitals.isDecomposed") != nil {
                resolved = userDefaults.bool(forKey: "purah.vitals.isDecomposed")
            } else {
                resolved = false
            }
            _cachedVitalsDecomposed = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            _cachedVitalsDecomposed = newValue
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            storage.set(newValue, forKey: "isDecomposed")
        }
    }
    package var _vitalsEnabledMetrics: [VitalsMetricType] {
        get {
            _ = _pluginStorageRevision
            if let cached = _cachedVitalsEnabledMetrics { return cached }
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            let resolved: [VitalsMetricType]
            if let metrics = storage.codable(forKey: "enabledMetrics", as: [VitalsMetricType].self) {
                resolved = metrics
            } else if let arr = userDefaults.stringArray(forKey: "purah.vitals.enabledMetrics") {
                let parsed = arr.compactMap { VitalsMetricType(rawValue: $0) }
                resolved = parsed.isEmpty ? [.cpu, .ram, .gpu] : parsed
            } else {
                resolved = [.cpu, .ram, .gpu]
            }
            _cachedVitalsEnabledMetrics = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            _cachedVitalsEnabledMetrics = newValue
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "enabledMetrics")
            refreshLiveVitalsBreaches()
        }
    }
    package var _vitalsThresholds: VitalsColorThresholds {
        get {
            _ = _pluginStorageRevision
            if let cached = _cachedVitalsThresholds { return cached }
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            let resolved: VitalsColorThresholds
            if let thresh = storage.codable(forKey: "thresholds", as: VitalsColorThresholds.self) {
                resolved = thresh
            } else if let data = userDefaults.data(forKey: "purah.vitals.thresholds"),
               let decoded = try? JSONDecoder().decode(VitalsColorThresholds.self, from: data) {
                resolved = decoded
            } else {
                resolved = VitalsColorThresholds()
            }
            _cachedVitalsThresholds = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            _cachedVitalsThresholds = newValue
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "thresholds")
            refreshLiveVitalsBreaches()
        }
    }

    /// Test seam for deterministic alert enumeration. Production reads the
    /// live singleton; alert tests inject a known breach.
    @ObservationIgnored
    package var _vitalsMetricsOverride: HardwareVitalsInfo?
    package var _isScriptsDecomposed: Bool {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            if storage.string(forKey: "isDecomposed") != nil {
                return storage.bool(forKey: "isDecomposed")
            }
            if userDefaults.object(forKey: "purah.scripts.isDecomposed") != nil {
                return userDefaults.bool(forKey: "purah.scripts.isDecomposed")
            }
            return true
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            storage.set(newValue, forKey: "isDecomposed")
        }
    }
    package var _scriptsEnabledActionIds: [String] {
        get {
            _ = _pluginStorageRevision
            if let cached = _cachedScriptsEnabledActionIds { return cached }
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            let resolved: [String]
            if let ids = storage.codable(forKey: "enabledActionIds", as: [String].self) {
                resolved = ids
            } else {
                resolved = userDefaults.stringArray(forKey: "purah.scripts.enabledActionIds") ?? []
            }
            _cachedScriptsEnabledActionIds = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            _cachedScriptsEnabledActionIds = newValue
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "enabledActionIds")
        }
    }
    public var _isAIDecomposed: Bool {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            if storage.string(forKey: "isDecomposed") != nil {
                return storage.bool(forKey: "isDecomposed")
            }
            if userDefaults.object(forKey: "purah.ai.isDecomposed") != nil {
                return userDefaults.bool(forKey: "purah.ai.isDecomposed")
            }
            return false
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.set(newValue, forKey: "isDecomposed")
        }
    }
    public var _aiRolePresets: [AIRolePreset] {
        get {
            _ = _pluginStorageRevision
            if let cached = _cachedAIRolePresets { return cached }
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            let resolved: [AIRolePreset]
            if let presets = storage.codable(forKey: "rolePresets", as: [AIRolePreset].self) {
                resolved = presets
            } else if let data = userDefaults.data(forKey: "purah.ai.rolePresets"),
               let decoded = try? JSONDecoder().decode([AIRolePreset].self, from: data) {
                resolved = decoded
            } else {
                resolved = AIRolePreset.defaultPresets
            }
            _cachedAIRolePresets = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            _cachedAIRolePresets = newValue
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "rolePresets")
            let enabledActionTypes = newValue.filter(\.isEnabled).compactMap { AIQuickActionType(rawValue: $0.id) }
            storage.setCodable(enabledActionTypes, forKey: "enabledActions")
        }
    }
    public var _aiEnabledActions: [AIQuickActionType] {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            if let actions = storage.codable(forKey: "enabledActions", as: [AIQuickActionType].self) {
                return actions
            }
            if let arr = userDefaults.stringArray(forKey: "purah.ai.enabledActions") {
                let parsed = arr.compactMap { AIQuickActionType(rawValue: $0) }
                if !parsed.isEmpty { return parsed }
            }
            return [.ask, .translate, .polish, .explainCode]
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "enabledActions")
            var currentPresets = self._aiRolePresets
            for i in currentPresets.indices {
                if let action = AIQuickActionType(rawValue: currentPresets[i].id) {
                    currentPresets[i].isEnabled = newValue.contains(action)
                }
            }
            _cachedAIRolePresets = currentPresets
            storage.setCodable(currentPresets, forKey: "rolePresets")
        }
    }
    package var _terminalFontFamily: String {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            return storage.string(forKey: "fontFamily") ?? "Auto (Nerd Font)"
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            storage.set(newValue, forKey: "fontFamily")
        }
    }
    package var _terminalFontSize: Double {
        get {
            _ = _pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            let size = storage.double(forKey: "fontSize")
            return size > 0 ? size : 11.5
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            storage.set(newValue, forKey: "fontSize")
        }
    }

    public var scriptsEnabledActions: [ScriptActionItem] {
        let all = ScriptRunwayService.shared.actions
        let ids = _scriptsEnabledActionIds
        if ids.isEmpty {
            return all
        }
        let filtered = all.filter { ids.contains($0.id) }
        return filtered.isEmpty ? all : filtered
    }

    private static func defaultEvents() -> [CalendarEventItem] {
        let cal = Calendar.current
        let today = Date()
        let d1 = cal.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? today
        let d2 = cal.date(bySettingHour: 11, minute: 30, second: 0, of: today) ?? today
        let d3 = cal.date(bySettingHour: 14, minute: 0, second: 0, of: today) ?? today
        let d4 = cal.date(bySettingHour: 15, minute: 0, second: 0, of: today) ?? today
        return [
            CalendarEventItem(id: "default-event-1", title: "Architecture Review", location: "Central Workshop", startTime: d1, endTime: d2),
            CalendarEventItem(id: "default-event-2", title: "Environmental Monitoring", location: "Observation Station", startTime: d3, endTime: d4)
        ]
    }

    private static func defaultTodos() -> [TodoItem] {
        [
            TodoItem(title: "Calibrate left tactile edge sensor", isCompleted: true),
            TodoItem(title: "Update energy waveform telemetry", isCompleted: false),
            TodoItem(title: "Verify multi-display adaptive layout", isCompleted: false),
            TodoItem(title: "Tune Fitts Law flick threshold filtering", isCompleted: false)
        ]
    }

    @ObservationIgnored
    // See `_marketManager`: visible to the store's own extensions across files.
    /// Debounce handle for layout persistence. Stays in the class: an
    /// extension cannot hold stored properties.
    @ObservationIgnored var debouncedSaveTask: Task<Void, Never>? = nil

    let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        self.pods = Self.defaultPods()
        registerDefaultCapabilityProviders()
        let hasCustomPods = userDefaults.object(forKey: "purah.pods") != nil
        loadPersistentState()
        if !hasCustomPods {
            autoLayoutAll()
        } else {
            // Re-apply dynamic minLength calculation without resetting custom shortened layouts
            for idx in pods.indices {
                let pod = pods[idx]
                let screenH = max(Double(availableScreenHeight(for: pod.edge)), 400.0)
                if isDynamicBreathingEnabled {
                    pods[idx].minLength = max(28.0 / screenH, 0.035)
                } else if pod.minLength > 0.06 {
                    let minPt = Double(minimumDrawerHeight(for: pod.id))
                    pods[idx].minLength = min(max(minPt / screenH, 0.07), max(pod.range.length, 0.07))
                }
            }
            invalidateLayoutCache()
        }
    }

    private func registerDefaultCapabilityProviders() {
        registerCapabilityProvider(DefaultCalendarCapabilityProvider())
        registerCapabilityProvider(DefaultTodoCapabilityProvider())
        registerCapabilityProvider(DefaultVitalsCapabilityProvider())
        registerCapabilityProvider(DefaultScriptsCapabilityProvider())
        registerCapabilityProvider(DefaultAICapabilityProvider())
        registerCapabilityProvider(DefaultCompositeCapabilityProvider(podId: "music", minHeight: 110.0, adaptiveWidth: 360.0, preferredHeight: 295.0))
        registerCapabilityProvider(DefaultCompositeCapabilityProvider(podId: "shelf", minHeight: 130.0, adaptiveWidth: 360.0, preferredHeight: 250.0))
        registerCapabilityProvider(DefaultCompositeCapabilityProvider(podId: "notes", minHeight: 130.0, adaptiveWidth: 320.0, preferredHeight: 280.0))
        registerCapabilityProvider(DefaultCompositeCapabilityProvider(podId: "terminal", minHeight: 120.0, adaptiveWidth: 520.0, preferredHeight: 280.0))
        registerCapabilityProvider(DefaultClipboardCapabilityProvider())
    }


    public func autoLayoutAll() {
        // 1. Reset Manual Overrides & Update Minimum Floors
        for idx in pods.indices {
            pods[idx].preferredExpandedHeight = nil
            let screenH = max(Double(availableScreenHeight(for: pods[idx].edge)), 600.0)
            pods[idx].minLength = isDynamicBreathingEnabled ? max(28.0 / screenH, 0.035) : max(Double(minimumDrawerHeight(for: pods[idx].id)) / screenH, 0.07)
        }

        // 2. Smart Page & Stack Consolidation per Edge (.left, .right)
        for edge in [MountEdge.left, .right] {
            let screenH = max(Double(availableScreenHeight(for: edge)), 600.0)
            let enabledIndices = pods.indices.filter { pods[$0].edge == edge && pods[$0].isEnabled }
            guard !enabledIndices.isEmpty else { continue }

            // Group enabledIndices into Stack-preserving clusters
            var clusters: [[Int]] = []
            var visitedGroupIds = Set<String>()
            var visitedIndices = Set<Int>()

            for idx in enabledIndices {
                if visitedIndices.contains(idx) { continue }
                if let groupId = pods[idx].majorGroupId {
                    if !visitedGroupIds.contains(groupId) {
                        visitedGroupIds.insert(groupId)
                        let groupIndices = enabledIndices.filter { pods[$0].majorGroupId == groupId }
                        let sortedGroup = groupIndices.sorted { pods[$0].range.start < pods[$1].range.start }
                        clusters.append(sortedGroup)
                        visitedIndices.formUnion(sortedGroup)
                    }
                } else {
                    clusters.append([idx])
                    visitedIndices.insert(idx)
                }
            }

            // Sort clusters ergonomically by (firstPod.preferredZone, -clusterAvgWeight, firstPod.range.start)
            clusters.sort { c1, c2 in
                let p1 = pods[c1[0]]
                let p2 = pods[c2[0]]
                if p1.preferredZone != p2.preferredZone {
                    return p1.preferredZone < p2.preferredZone
                }
                let w1 = c1.reduce(0.0) { $0 + pods[$1].ergonomicWeight } / Double(c1.count)
                let w2 = c2.reduce(0.0) { $0 + pods[$1].ergonomicWeight } / Double(c2.count)
                if w1 != w2 {
                    return w1 > w2
                }
                return p1.range.start < p2.range.start
            }

            // Assign pageIndex based on isDynamicBreathingEnabled
            if isDynamicBreathingEnabled {
                let compactFloorSum = clusters.reduce(0.0) { sum, cluster in
                    sum + (cluster.count >= 2 ? Double(cluster.count) * 26.0 : 42.0) + 8.0
                }
                let pageBudget = max(screenH - 96.0, 260.0)
                if compactFloorSum <= pageBudget {
                    for cluster in clusters {
                        for idx in cluster {
                            pods[idx].pageIndex = 0
                        }
                    }
                    setRailPage(0, for: edge)
                } else {
                    var curPage = 0
                    var curPageHeight = 0.0
                    for cluster in clusters {
                        let clusterH = (cluster.count >= 2 ? Double(cluster.count) * 26.0 : 42.0) + 8.0
                        if curPageHeight > 0 && curPageHeight + clusterH > pageBudget {
                            curPage += 1
                            curPageHeight = 0.0
                        }
                        for idx in cluster {
                            pods[idx].pageIndex = curPage
                        }
                        curPageHeight += clusterH
                    }
                    setRailPage(min(currentRailPage(for: edge), curPage), for: edge)
                }
            } else {
                let pageBudget = max(screenH - 96.0, 260.0)
                var curPage = 0
                var curPageHeight = 0.0
                for cluster in clusters {
                    let clusterRequiredH: Double
                    if cluster.count >= 2 {
                        clusterRequiredH = max(155.0, Double(cluster.count) * 48.0)
                    } else {
                        clusterRequiredH = Double(minimumDrawerHeight(for: pods[cluster[0]].id))
                    }
                    let clusterTotalH = clusterRequiredH + 8.0
                    if curPageHeight > 0 && curPageHeight + clusterTotalH > pageBudget {
                        curPage += 1
                        curPageHeight = 0.0
                    }
                    for idx in cluster {
                        pods[idx].pageIndex = curPage
                    }
                    curPageHeight += clusterTotalH
                }
                setRailPage(min(currentRailPage(for: edge), curPage), for: edge)
            }

            // Distribute Full-Rail Golden Proportions Within Each Page
            let sortedPodIndices = clusters.flatMap { $0 }
            let pageIndices = Array(Set(sortedPodIndices.map { pods[$0].pageIndex })).sorted()
            var groupedByPage: [(Int, [Int])] = []
            for page in pageIndices {
                let pagePods = sortedPodIndices.filter { pods[$0].pageIndex == page }
                groupedByPage.append((page, pagePods))
            }

            let pageCount = groupedByPage.count
            let safeStart = pageCount > 1 ? (48.0 / screenH) : 0.02
            let safeTotalSpan = pageCount > 1 ? ((screenH - 96.0) / screenH) : 0.94
            let gap = 8.0 / screenH

            for (_, pagePodIndices) in groupedByPage {
                let totalGaps = Double(max(pagePodIndices.count - 1, 0)) * gap
                let usableSpan = max(safeTotalSpan - totalGaps, Double(pagePodIndices.count) * 0.05)

                var weights: [Double] = []
                var minRatios: [Double] = []
                for idx in pagePodIndices {
                    let prefH = Double(preferredDrawerHeight(for: pods[idx].id))
                    let minH = Double(minimumDrawerHeight(for: pods[idx].id))
                    let weight = max(pods[idx].ergonomicWeight, 15.0) * max(prefH, minH)
                    weights.append(weight)
                    minRatios.append(minH / screenH)
                }

                let totalWeight = max(weights.reduce(0.0, +), 1.0)
                let sumMinRatios = minRatios.reduce(0.0, +)

                var lengths: [Double] = []
                if sumMinRatios <= usableSpan {
                    let surplus = usableSpan - sumMinRatios
                    for i in pagePodIndices.indices {
                        let len = minRatios[i] + surplus * (weights[i] / totalWeight)
                        lengths.append(len)
                    }
                } else {
                    for i in pagePodIndices.indices {
                        let len = usableSpan * (weights[i] / totalWeight)
                        lengths.append(len)
                    }
                }

                var curStart = safeStart
                for (offset, idx) in pagePodIndices.enumerated() {
                    let len = lengths[offset]
                    pods[idx].range = NormalizedRange(start: curStart, length: len)
                    curStart += len + gap
                }
            }
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func togglePodEnabled(id: String) {
        guard let index = pods.firstIndex(where: { $0.id == id }) else { return }
        let pod = pods[index]
        if !pod.isEnabled {
            pods[index].isEnabled = true
            let screenH = max(Double(availableScreenHeight(for: pod.edge)), 400.0)
            if !isDynamicBreathingEnabled {
                let minPt = Double(minimumDrawerHeight(for: pod.id))
                pods[index].minLength = max(minPt / screenH, 0.07)
            }
            if !isDynamicBreathingEnabled {
                let pages = paginatedPods(for: pod.edge, totalHeight: screenH)
                if pages.count > 1 {
                    setRailPage(pages.count - 1, for: pod.edge)
                    DiagnosticLogger.shared.warn("Store", "Page overflow toast triggered for edge=\(pod.edge)")
                    onCapacityWarningToast?("layout.toast.pageOverflow".localized)
                }
            }
            onPodEnabledChanged?(id, true)
        } else {
            let oldGroupId = pods[index].majorGroupId
            pods[index].isEnabled = false
            pods[index].majorGroupId = nil
            if let oldGroupId = oldGroupId {
                let remainingIndices = pods.indices.filter {
                    pods[$0].edge == pod.edge && pods[$0].isEnabled && pods[$0].majorGroupId == oldGroupId
                }
                if remainingIndices.count < 2 {
                    for remIdx in remainingIndices {
                        pods[remIdx].majorGroupId = nil
                    }
                }
            }
            // A disabled pod must not keep the rail busy: `isRailBusy` stayed
            // true on a disabled pod, so a pending profile switch never applied.
            let ownsDrawer = activeDrawerPodId == id
                || activeDrawerItemId == id
                || activeDrawerItemId.flatMap { self.pod(forItemId: $0)?.id } == id
                || pendingHoverPodId == id
            if ownsDrawer {
                dismissActiveDrawer()
            } else if hoveredPodId == id {
                hoveredPodId = nil
            }
            onPodEnabledChanged?(id, false)
        }
        _marketManager?.enabledPluginIds = Set(pods.filter(\.isEnabled).map(\.id))
        _marketManager?.savePersistentState()
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    /// Drops every pod whose id has no implementation behind it.
    ///
    /// A saved layout outlives the code that produced it: a dynamically loaded
    /// plugin can be unloaded, uninstalled or simply deleted from the project,
    /// and its pod then renders a bare rail bar with no drawer to open. The
    /// caller supplies `hasImplementation` because the store cannot see plugin
    /// code — `PurahUI` owns the registry, and `PurahCore` must not depend on it.
    ///
    /// Built-in pods are never candidates: their ids are the product's own
    /// vocabulary, and a transient registration gap must not delete a user's
    /// carefully sculpted layout. Only unknown ids are pruned, which is exactly
    /// the set that could never open a drawer.
    ///
    /// - Parameter hasImplementation: Whether a live plugin exists for an id.
    /// - Returns: The ids that were removed.
    @discardableResult
    public func pruneOrphanedPods(hasImplementation: (String) -> Bool) -> [String] {
        let builtInIds = Set(Self.defaultPods().map(\.id))
        let orphanIds = pods
            .map(\.id)
            .filter { !builtInIds.contains($0) && !hasImplementation($0) }
        guard !orphanIds.isEmpty else { return [] }

        let removed = Set(orphanIds)
        let activeIsRemoved = activeDrawerPodId.map { removed.contains($0) } ?? false
        let activeItemPodIsRemoved = activeDrawerItemId.flatMap { self.pod(forItemId: $0)?.id }.map { removed.contains($0) } ?? false
        let pendingIsRemoved = pendingHoverPodId.map { removed.contains($0) } ?? false
        if activeIsRemoved || activeItemPodIsRemoved || pendingIsRemoved {
            dismissActiveDrawer()
        }
        pinnedDrawerItemIds = pinnedDrawerItemIds.filter { itemId in
            !removed.contains { itemId == $0 || itemId.hasPrefix("\($0)-") }
        }
        let affectedEdges = Set(pods.filter { removed.contains($0.id) }.map(\.edge))
        pods.removeAll { removed.contains($0.id) }
        for id in orphanIds {
            unregisterCapabilityProvider(for: id)
            // The pod is gone; its persisted bar ↔ chips choice must not
            // survive to silently apply if the plugin is reinstalled.
            externalDecomposedStates.removeValue(forKey: id)
        }
        userDefaults.set(externalDecomposedStates, forKey: Self.externalDecomposedKey)
        if let market = _marketManager {
            var installed = market.installedPluginIds
            var enabled = market.enabledPluginIds
            installed.subtract(removed)
            enabled.subtract(removed)
            market.installedPluginIds = installed
            market.enabledPluginIds = enabled
        }

        // Reflow only the rails that lost a pod. `autoLayoutAll()` would also
        // discard the user's hand-sculpted heights and zone ordering, which has
        // nothing to do with a plugin disappearing.
        for edge in affectedEdges {
            normalizePageRanges(for: edge)
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
        DiagnosticLogger.shared.info("Store", "Pruned orphaned pods: \(orphanIds.joined(separator: ", "))")
        return orphanIds
    }

    public func fillRail(podId: String) {
        guard let currentPod = pods.first(where: { $0.id == podId && $0.isEnabled }) else { return }
        let edge = currentPod.edge
        let screenH = max(Double(availableScreenHeight(for: edge)), 600.0)
        let pages = paginatedPods(for: edge, totalHeight: screenH)
        let isPaged = pages.count > 1
        // Sorted *ids*: the array below is a value snapshot, so a mutation made
        // earlier in this function would leave stale `range` values behind.
        let railPodIds = pods.filter {
            $0.edge == edge && $0.isEnabled && (!isPaged || $0.pageIndex == currentPod.pageIndex)
        }.sorted { $0.range.start < $1.range.start }.map(\.id)
        guard let currentIndex = railPodIds.firstIndex(of: podId),
              let podIndex = pods.firstIndex(where: { $0.id == podId }) else { return }
        // Live lookup: `railPods` below is indexed by id, never by snapshot.
        func livePod(_ id: String) -> SlotPod? { pods.first(where: { $0.id == id }) }

        // The layout engine spaces pods by a physical 8pt; deriving the gap the
        // same way here keeps "fill rail" consistent with auto-layout instead of
        // drifting to a different value on non-900pt screens.
        let railGap = 8.0 / screenH

        if isPaged && railPodIds.count >= 2 {
            // In Paged Spaces, expand target pod to fill maximum space on its page while compressing siblings on the same page to minLength
            let gap = railGap
            let totalGaps = Double(max(railPodIds.count - 1, 0)) * gap
            let otherMins = railPodIds.enumerated().reduce(0.0) { acc, pair in
                if pair.offset == currentIndex { return acc }
                guard let p = livePod(pair.element) else { return acc }
                let minH = Double(minimumDrawerHeight(for: p.id))
                return acc + max(p.minLength, minH / screenH)
            }
            let targetLen = max(0.94 - totalGaps - otherMins, max(currentPod.minLength, Double(minimumDrawerHeight(for: podId)) / screenH))
            var curStart = 0.02
            for (offset, id) in railPodIds.enumerated() {
                guard let p = livePod(id),
                      let idx = pods.firstIndex(where: { $0.id == id }) else { continue }
                let minH = Double(minimumDrawerHeight(for: p.id))
                let len = (offset == currentIndex) ? targetLen : max(p.minLength, minH / screenH)
                pods[idx].range = NormalizedRange(start: curStart, length: len)
                curStart += len + gap
            }
        } else if currentIndex == railPodIds.count - 1 {
            // Last pod on the rail (e.g. Music): expand length down to 0.98 to fill all remaining space!
            let start = pods[podIndex].range.start
            let newLength = max(0.98 - start, currentPod.minLength)
            pods[podIndex].range.length = newLength
        } else {
            // Expand towards successor above/below, stopping one rail gap short so
            // the rigid zero-overlap invariant still holds. When the successor
            // already sits closer than the pod's *current* length (tightly packed
            // rail) there is nothing ergonomically sane to gain, so leave the pod
            // untouched instead of shrinking it or spilling over the neighbour.
            guard let nextPod = livePod(railPodIds[currentIndex + 1]) else { return }
            let start = pods[podIndex].range.start
            let allowedLength = nextPod.range.start - start - railGap
            guard allowedLength > pods[podIndex].range.length, allowedLength >= currentPod.minLength else { return }
            pods[podIndex].range.length = allowedLength
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func updatePodRange(id: String, newRange: NormalizedRange) {
        guard let pod = pods.first(where: { $0.id == id }) else { return }
        let screenH = max(Double(availableScreenHeight(for: pod.edge)), 600.0)
        let pages = paginatedPods(for: pod.edge, totalHeight: screenH)
        let isPaged = pages.count > 1
        if isPaged {
            // Pagination can split one logical page into several physical pages,
            // so the solver must see the pods actually drawn beside the dragged
            // one. Handing it the whole logical page let the minimums sum past
            // 1.0, which the solver clamped into a zero-length range and the
            // store then persisted.
            let pagePods = pages.first(where: { page in page.contains { $0.id == id } })
                ?? pods.filter { $0.edge == pod.edge && $0.isEnabled && $0.pageIndex == pod.pageIndex }
            let resolvedPagePods = SpringConstraintSolver.resolve(
                draggedPodId: id,
                newRange: newRange,
                allPods: pagePods,
                on: pod.edge,
                minRatioProvider: { p in
                    let minH = self.standaloneMinimumRailHeight(for: p.id)
                    return max(minH / screenH, 0.05)
                }
            )
            var resolvedMap = Dictionary(resolvedPagePods.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if var updatedTarget = resolvedMap[id] {
                updatedTarget.minLength = min(updatedTarget.minLength, 0.05)
                resolvedMap[id] = updatedTarget
            }
            pods = pods.map { resolvedMap[$0.id] ?? $0 }
        } else {
            var resolved = SpringConstraintSolver.resolve(
                draggedPodId: id,
                newRange: newRange,
                allPods: pods,
                on: pod.edge,
                minRatioProvider: { p in
                    if self.isDynamicBreathingEnabled || p.majorGroupId != nil {
                        return max(28.0 / screenH, 0.035)
                    }
                    let minH = self.standaloneMinimumRailHeight(for: p.id)
                    return max(minH / screenH, 0.05)
                }
            )
            if let idx = resolved.firstIndex(where: { $0.id == id }) {
                resolved[idx].minLength = min(resolved[idx].minLength, 0.05)
            }
            pods = resolved
        }
        invalidateLayoutCache()
        scheduleSavePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func movePod(id: String, to edge: MountEdge) {
        guard pods.contains(where: { $0.id == id }) else { return }
        splitPodFromMajorGroup(id: id)
        guard let index = pods.firstIndex(where: { $0.id == id }) else { return }
        pods[index].edge = edge
        pods[index].majorGroupId = nil
        pods[index].pageIndex = 0
        autoLayoutAll()
        onWindowsRebuildNeeded?()
    }

    // MARK: - Pod Reordering & Position Swapping
    public enum PodMoveDirection: Sendable {
        case up
        case down
    }

    public func canMovePod(id: String, direction: PodMoveDirection) -> Bool {
        guard let currentPod = pods.first(where: { $0.id == id && $0.isEnabled }) else { return false }
        // Order is per page: ranges on page 2 are 0…1 on their own, so a pod
        // there would have been swapped with a neighbour it never meets.
        let railPods = pods.filter {
            $0.edge == currentPod.edge && $0.isEnabled && $0.pageIndex == currentPod.pageIndex
        }
            .sorted { $0.range.start < $1.range.start }
        guard let currentIndex = railPods.firstIndex(where: { $0.id == id }) else { return false }
        switch direction {
        case .up:
            return currentIndex > 0
        case .down:
            return currentIndex < railPods.count - 1
        }
    }

    public func movePodInOrder(id: String, direction: PodMoveDirection) {
        guard let currentPod = pods.first(where: { $0.id == id && $0.isEnabled }) else { return }
        let edge = currentPod.edge
        let railPods = pods.filter {
            $0.edge == edge && $0.isEnabled && $0.pageIndex == currentPod.pageIndex
        }
            .sorted { $0.range.start < $1.range.start }

        guard let currentIndex = railPods.firstIndex(where: { $0.id == id }) else { return }

        let targetIndex: Int
        switch direction {
        case .up:
            targetIndex = currentIndex - 1
        case .down:
            targetIndex = currentIndex + 1
        }

        guard targetIndex >= 0 && targetIndex < railPods.count else { return }
        let targetPod = railPods[targetIndex]

        swapPods(id1: currentPod.id, id2: targetPod.id)
    }

    public func swapPods(id1: String, id2: String) {
        guard let idx1 = pods.firstIndex(where: { $0.id == id1 }),
              let idx2 = pods.firstIndex(where: { $0.id == id2 }) else { return }

        let p1 = pods[idx1]
        let p2 = pods[idx2]
        guard p1.edge == p2.edge, p1.pageIndex == p2.pageIndex else { return }

        let start1 = p1.range.start
        let start2 = p2.range.start

        if start1 < start2 {
            // p1 is above p2 -> p2 moves up, p1 moves down
            let newP2Start = start1
            let newP1Start = start1 + p2.range.length + 0.02
            pods[idx2].range.start = newP2Start
            pods[idx1].range.start = newP1Start
        } else {
            // p1 is below p2 -> p1 moves up, p2 moves down
            let newP1Start = start2
            let newP2Start = start2 + p1.range.length + 0.02
            pods[idx1].range.start = newP1Start
            pods[idx2].range.start = newP2Start
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    // MARK: - Magnetic Pod Snapping
    public enum SnapTarget: Sendable {
        case predecessor // Snap to bottom of the pod above
        case successor   // Snap to top of the pod below
        case top         // Snap to top of the rail
    }

    public func hasGapAbove(id: String) -> Bool {
        guard let currentPod = pods.first(where: { $0.id == id && $0.isEnabled }) else { return false }
        let railPods = pods.filter {
            $0.edge == currentPod.edge
                && $0.isEnabled
                && max(0, $0.pageIndex) == max(0, currentPod.pageIndex)
        }
            .sorted { $0.range.start < $1.range.start }
        guard let currentIndex = railPods.firstIndex(where: { $0.id == id }), currentIndex > 0 else { return false }
        let prev = railPods[currentIndex - 1]
        let gap = currentPod.range.start - (prev.range.start + prev.range.length)
        let bottomGap = (currentIndex == railPods.count - 1) ? (0.98 - (currentPod.range.start + currentPod.range.length)) : 0.0
        return gap > 0.015 || bottomGap > 0.04
    }

    public func snapPod(id: String, to target: SnapTarget) {
        guard let currentPod = pods.first(where: { $0.id == id && $0.isEnabled }) else { return }
        let edge = currentPod.edge
        let railPods = pods.filter {
            $0.edge == edge
                && $0.isEnabled
                && max(0, $0.pageIndex) == max(0, currentPod.pageIndex)
        }
            .sorted { $0.range.start < $1.range.start }

        guard let currentIndex = railPods.firstIndex(where: { $0.id == id }) else { return }
        guard let podIndex = pods.firstIndex(where: { $0.id == id }) else { return }

        let minGap = 0.012

        switch target {
        case .predecessor:
            if currentIndex > 0 {
                let prev = railPods[currentIndex - 1]
                let newStart = prev.range.start + prev.range.length + minGap
                pods[podIndex].range.start = min(newStart, 0.96 - currentPod.range.length)
                // If this is the last pod on the rail, stretch length down to fill all remaining space to 0.98!
                if currentIndex == railPods.count - 1 {
                    let availableDown = max(0.98 - pods[podIndex].range.start, currentPod.minLength)
                    pods[podIndex].range.length = availableDown
                }
            } else {
                pods[podIndex].range.start = 0.02
            }
        case .successor:
            if currentIndex < railPods.count - 1 {
                let next = railPods[currentIndex + 1]
                let newStart = next.range.start - currentPod.range.length - minGap
                pods[podIndex].range.start = max(newStart, 0.02)
            }
        case .top:
            pods[podIndex].range.start = 0.02
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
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

    public static func defaultPods() -> [SlotPod] {
        [
            // Left Rail (top to bottom): vitals, shelf, clipboard, notes
            SlotPod(id: "vitals", name: "Vitals", systemIcon: "waveform.path.ecg", edge: .left, range: .init(start: 0.02, length: 0.244), ambientStyle: .progressTimeline, preferredZone: .glance, ergonomicWeight: 35, minLength: 0.18, isEnabled: true, defaultColorHex: "#00E5A3"),
            SlotPod(id: "shelf", name: "Shelf", systemIcon: "tray.fill", edge: .left, range: .init(start: 0.273, length: 0.228), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 35, minLength: 0.16, isEnabled: true, defaultColorHex: "#2ED573", majorGroupId: "major_left_default"),
            SlotPod(id: "clipboard", name: "Clipboard", systemIcon: "doc.on.clipboard.fill", edge: .left, range: .init(start: 0.510, length: 0.217), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 20, minLength: 0.08, isEnabled: true, drawerWidth: 380, defaultColorHex: "#FF9F0A", majorGroupId: "major_left_default"),
            SlotPod(id: "notes", name: "Notes", systemIcon: "note.text", edge: .left, range: .init(start: 0.736, length: 0.224), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 30, minLength: 0.12, isEnabled: true, drawerWidth: 320, defaultColorHex: "#FFD166", majorGroupId: "major_left_default"),

            // Right Rail (top to bottom): calendar, todo, ai, terminal, music, scripts
            SlotPod(id: "calendar", name: "Calendar", systemIcon: "calendar", edge: .right, range: .init(start: 0.02, length: 0.165), ambientStyle: .progressTimeline, preferredZone: .glance, ergonomicWeight: 40, minLength: 0.15, isEnabled: true, defaultColorHex: "#FF5A60", majorGroupId: "major_right_top"),
            SlotPod(id: "todo", name: "Todos", systemIcon: "checklist", edge: .right, range: .init(start: 0.189, length: 0.187), ambientStyle: .segmentGauge, preferredZone: .glance, ergonomicWeight: 35, minLength: 0.15, isEnabled: true, defaultColorHex: "#FF9E0A", majorGroupId: "major_right_top"),
            SlotPod(id: "ai", name: "AI", systemIcon: "sparkles", edge: .right, range: .init(start: 0.381, length: 0.192), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 38, minLength: 0.18, isEnabled: true, drawerWidth: 420, defaultColorHex: "#A855F7"),
            SlotPod(id: "terminal", name: "Terminal", systemIcon: "apple.terminal.fill", edge: .right, range: .init(start: 0.589, length: 0.111), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 25, minLength: 0.11, isEnabled: true, drawerWidth: 520, defaultColorHex: "#00F5D4", majorGroupId: "major_right_bottom"),
            SlotPod(id: "music", name: "Music", systemIcon: "waveform", edge: .right, range: .init(start: 0.714, length: 0.117), ambientStyle: .waveLevelMeter, preferredZone: .quickFlick, ergonomicWeight: 25, minLength: 0.11, isEnabled: true, drawerWidth: 360, defaultColorHex: "#FF2D55", majorGroupId: "major_right_bottom"),
            SlotPod(id: "scripts", name: "Scripts", systemIcon: "terminal.fill", edge: .right, range: .init(start: 0.846, length: 0.114), ambientStyle: .ghostDot, preferredZone: .quickFlick, ergonomicWeight: 30, minLength: 0.11, isEnabled: true, defaultColorHex: "#6C5CE7", majorGroupId: "major_right_bottom")
        ]
    }
}
