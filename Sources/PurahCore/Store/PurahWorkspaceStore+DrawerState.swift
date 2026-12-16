// Sources/PurahCore/Store/PurahWorkspaceStore+DrawerState.swift
import Foundation
import CoreGraphics
import SwiftUI

/// High-frequency drawer activation, dismissal, hover, pinning, and transient
/// overlay hit-region state, backed by `PurahDrawerStateStore`.
extension PurahWorkspaceStore {
    // MARK: - Drawer & Hover Forwarding Properties

    public var activeDrawerPodId: String? {
        get { drawerState.activeDrawerPodId }
        set {
            drawerState.activeDrawerPodId = newValue
            // A held profile switch waits for exactly this: the drawer closing.
            if newValue == nil { flushPendingProfileSwitchIfIdle() }
        }
    }

    public var activeDrawerItemId: String? {
        get { drawerState.activeDrawerItemId }
        set {
            drawerState.activeDrawerItemId = newValue
            if newValue == nil { flushPendingProfileSwitchIfIdle() }
        }
    }

    public var activePodId: String? {
        get { activeDrawerPodId }
        set { activeDrawerPodId = newValue }
    }

    public var hoveredPodId: String? {
        get { drawerState.hoveredPodId }
        set { drawerState.hoveredPodId = newValue }
    }

    var pendingHoverPodId: String? {
        get { drawerState.pendingHoverPodId }
        set { drawerState.pendingHoverPodId = newValue }
    }

    /// Test-only opt-in to exercise the production Frame-0 -> Frame-1 `DispatchQueue.main.async`
    /// drawer activation path even when `Self.isTestingEnvironment` is true.
    public var forcesAsyncFrameSplitForTesting: Bool {
        get { drawerState.forcesAsyncFrameSplitForTesting }
        set { drawerState.forcesAsyncFrameSplitForTesting = newValue }
    }

    public var isDrawerPinned: Bool {
        get { drawerState.isDrawerPinned }
        set { drawerState.isDrawerPinned = newValue }
    }

    public var pinnedDrawerItemIds: Set<String> {
        get { drawerState.pinnedDrawerItemIds }
        set { drawerState.pinnedDrawerItemIds = newValue }
    }

    public var isDraggingFromDrawer: Bool {
        get { drawerState.isDraggingFromDrawer }
        set { drawerState.isDraggingFromDrawer = newValue }
    }

    public var dragHoveredPodId: String? {
        get { drawerState.dragHoveredPodId }
        set {
            if drawerState.dragHoveredPodId != newValue {
                drawerState.dragHoveredPodId = newValue
            }
        }
    }

    public func isRailDragInteractive(on edge: MountEdge) -> Bool {
        drawerState.railDragInteractiveEdges.contains(edge)
    }

    public func setRailDragInteractive(_ interactive: Bool, for edge: MountEdge) {
        if interactive {
            if !drawerState.railDragInteractiveEdges.contains(edge) {
                drawerState.railDragInteractiveEdges.insert(edge)
            }
        } else if drawerState.railDragInteractiveEdges.contains(edge) {
            drawerState.railDragInteractiveEdges.remove(edge)
        }
    }

    public func clearAllRailDragHoverState() {
        if drawerState.dragHoveredPodId != nil {
            drawerState.dragHoveredPodId = nil
        }
        if !drawerState.railDragInteractiveEdges.isEmpty {
            drawerState.railDragInteractiveEdges.removeAll()
        }
    }

    public var handoffActivationHoldUntil: Date? {
        get { drawerState.handoffActivationHoldUntil }
        set { drawerState.handoffActivationHoldUntil = newValue }
    }

    public var handoffActivationHoldEdge: MountEdge? {
        get { drawerState.handoffActivationHoldEdge }
        set { drawerState.handoffActivationHoldEdge = newValue }
    }

    public var handoffActivationHoldPodId: String? {
        get { drawerState.handoffActivationHoldPodId }
        set { drawerState.handoffActivationHoldPodId = newValue }
    }

    /// Activates `podId` (and optional stepped `itemId`) after a cross-pod handoff
    /// while establishing a transient hold so `EdgeMouseMonitor` does not dismiss
    /// or overwrite the target drawer before the user can move into it.
    public func activateDrawerForHandoff(
        podId: String,
        itemId: String? = nil,
        holdSeconds: TimeInterval = 2.2,
        now: Date = Date()
    ) {
        let targetEdge = pods.first(where: { $0.id == podId })?.edge ?? .right
        handoffActivationHoldPodId = podId
        handoffActivationHoldEdge = targetEdge
        handoffActivationHoldUntil = holdSeconds > 0 ? now.addingTimeInterval(holdSeconds) : nil
        activateDrawer(podId: podId, itemId: itemId)
    }

    public func clearHandoffActivationHold() {
        handoffActivationHoldUntil = nil
        handoffActivationHoldEdge = nil
        handoffActivationHoldPodId = nil
    }

    /// Returns true while a post-handoff drawer hold is still active (optionally
    /// scoped to a specific `edge`). Automatically clears expired or superseded holds.
    public func isHoldingHandoffDrawer(on edge: MountEdge? = nil, now: Date = Date()) -> Bool {
        guard let until = handoffActivationHoldUntil,
              let heldPodId = handoffActivationHoldPodId,
              let heldEdge = handoffActivationHoldEdge else {
            return false
        }
        if now >= until {
            clearHandoffActivationHold()
            return false
        }
        let isStillHeldTarget = (activeDrawerPodId == heldPodId)
            || (pendingHoverPodId == heldPodId)
            || (activeDrawerItemId.flatMap { pod(forItemId: $0)?.id } == heldPodId)
        guard isStillHeldTarget else {
            clearHandoffActivationHold()
            return false
        }
        if let edge {
            return heldEdge == edge
        }
        return true
    }

    public var activePreviewScreenFrame: CGRect? {
        get { drawerState.activePreviewScreenFrame }
        set { drawerState.activePreviewScreenFrame = newValue }
    }

    /// An open in-drawer dropdown can extend past its drawer card. While it
    /// does, that transient panel is part of the interactive hit region too.
    public var activeDropdownScreenFrame: CGRect? {
        get { drawerState.activeDropdownScreenFrame }
        set { drawerState.activeDropdownScreenFrame = newValue }
    }

    /// A themed right-click menu lives in its own floating panel, outside the
    /// rail window. The edge monitor has to count it as interactive for the
    /// same reason it counts an open dropdown.
    public var activeContextMenuScreenFrame: CGRect? {
        get { drawerState.activeContextMenuScreenFrame }
        set { drawerState.activeContextMenuScreenFrame = newValue }
    }

    // MARK: - Pinning & Drawer Activation Lifecycle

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
        clearHandoffActivationHold()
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


    public func hasPinnedChild(for podId: String) -> Bool {
        capabilityProvider(for: podId)?.hasPinnedChild(store: self) ?? false
    }

    public func hasActiveOrPinnedChild(for podId: String) -> Bool {
        if let provider = capabilityProvider(for: podId) {
            return provider.hasPinnedChild(store: self) || (activeDrawerPodId == podId)
        }
        return false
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

}
