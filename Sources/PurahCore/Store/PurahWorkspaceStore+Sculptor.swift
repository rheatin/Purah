// Sources/PurahCore/Store/PurahWorkspaceStore+Sculptor.swift
import Foundation
import CoreGraphics

/// Live Rail Sculptor editing session, external pod drag-and-drop, major-pod
/// stacking/clustering, pagination controls, and rail auto-layout mutations.
extension PurahWorkspaceStore {
    // MARK: - Live Rail Sculptor & Stack Operations

    public var canRevertSculptSession: Bool {
        isLiveRailEditingMode && preSculptPodsSnapshot != nil && preSculptPodsSnapshot != pods
    }

    public func revertSculptSession() {
        guard isLiveRailEditingMode, let snapshot = preSculptPodsSnapshot else { return }
        pods = snapshot
        _marketManager?.enabledPluginIds = Set(pods.filter(\.isEnabled).map(\.id))
        _marketManager?.savePersistentState()
        invalidateLayoutCache()
        savePersistentState()
        _ = triggerControlHaptic(.alignment)
        onWindowsRebuildNeeded?()
    }

    public func setLiveRailEditingMode(_ enabled: Bool) {
        guard isLiveRailEditingMode != enabled else { return }
        if enabled {
            preSculptPodsSnapshot = pods
            dismissActiveDrawer()
        } else {
            preSculptPodsSnapshot = nil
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
        leftStripWidth: CGFloat = RailSpatialEngine.sculptorStripWidth,
        rightStripWidth: CGFloat = RailSpatialEngine.sculptorStripWidth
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
        let screenH = max(Double(availableScreenHeight(for: edge)), 600.0)
        let safeStart = 0.02
        let safeTotalSpan = 0.96
        let gap = min(8.0 / screenH, 0.015)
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
        let clampedStart = min(max(newStartRatio, 0.015), max(0.985 - totalSpan, 0.015))

        var curStart = clampedStart
        for idx in groupIndices {
            pods[idx].range.start = curStart
            curStart += pods[idx].range.length + subGap
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    /// Moves an entire Major Stack (all pods sharing `majorGroupId`) or standalone pod
    /// past a neighbor cluster (standalone or Major Stack) in `pods` array order while
    /// updating normalized `range.start`s monotonically across `[0.018 ... 0.982]`.
    public func reorderCluster(
        anchorPodId: String,
        beforeOrAfterTargetPodId targetPodId: String,
        placeAfter: Bool
    ) {
        guard anchorPodId != targetPodId,
              let anchorPod = pods.first(where: { $0.id == anchorPodId && $0.isEnabled }),
              let targetPod = pods.first(where: { $0.id == targetPodId && $0.isEnabled }) else { return }
        let edge = anchorPod.edge
        let pageIndex = max(0, anchorPod.pageIndex)
        guard targetPod.edge == edge, max(0, targetPod.pageIndex) == pageIndex else { return }

        let screenH = max(Double(availableScreenHeight(for: edge)), 600.0)
        let pages = paginatedPods(for: edge, totalHeight: screenH)
        let scopePods: [SlotPod] = pages.first(where: { page in
            page.contains(where: { $0.id == anchorPodId }) && page.contains(where: { $0.id == targetPodId })
        }) ?? pods.filter { $0.edge == edge && $0.isEnabled && max(0, $0.pageIndex) == pageIndex }
            .sorted { $0.range.start < $1.range.start }

        var pageClusters = clusterPods(scopePods)
        guard let srcClusterIdx = pageClusters.firstIndex(where: { cluster in cluster.contains(where: { $0.id == anchorPodId }) }),
              let rawDstClusterIdx = pageClusters.firstIndex(where: { cluster in cluster.contains(where: { $0.id == targetPodId }) }),
              srcClusterIdx != rawDstClusterIdx else { return }

        let wasFullFill = shouldAutoFillClusterPage(pageClusters, totalHeight: screenH, isPaged: pages.count > 1)
        let originalFirstStart = pageClusters.first?.first?.range.start ?? 0.018

        let movingCluster = pageClusters.remove(at: srcClusterIdx)
        guard let dstClusterIdx = pageClusters.firstIndex(where: { cluster in cluster.contains(where: { $0.id == targetPodId }) }) else { return }
        let insertIdx = placeAfter ? (dstClusterIdx + 1) : dstClusterIdx
        pageClusters.insert(movingCluster, at: insertIdx)

        let minStart = 0.018
        let maxEnd = 0.982
        let availableNorm = maxEnd - minStart
        let subGap = 0.004
        let clusterGap = min(8.0 / screenH, 0.012)

        let totalSubGaps = pageClusters.reduce(0.0) { acc, cl in
            acc + Double(max(cl.count - 1, 0)) * subGap
        }
        let totalClusterGaps = Double(max(pageClusters.count - 1, 0)) * clusterGap
        let totalGaps = totalSubGaps + totalClusterGaps
        let allOrderedPods = pageClusters.flatMap { $0 }
        let rawLengths = allOrderedPods.map { max($0.range.length, 0.03) }
        let rawPodSum = rawLengths.reduce(0.0, +)
        let usablePodSpan = max(availableNorm - totalGaps, Double(allOrderedPods.count) * 0.03)

        let scale: Double
        if rawPodSum > usablePodSpan || wasFullFill {
            scale = usablePodSpan / max(rawPodSum, 0.0001)
        } else {
            scale = 1.0
        }

        let totalNewSpan = rawPodSum * scale + totalGaps
        var curStart: Double
        if wasFullFill || rawPodSum > usablePodSpan || originalFirstStart <= 0.022 {
            curStart = minStart
        } else {
            curStart = min(max(originalFirstStart, minStart), max(maxEnd - totalNewSpan, minStart))
        }

        var updatedById: [String: SlotPod] = [:]
        var orderedRebuiltPods: [SlotPod] = []
        for (cIdx, cluster) in pageClusters.enumerated() {
            for (pIdx, var pod) in cluster.enumerated() {
                let len = max(pod.range.length, 0.03) * scale
                pod.range = NormalizedRange(start: curStart, length: len)
                updatedById[pod.id] = pod
                orderedRebuiltPods.append(pod)
                if pIdx < cluster.count - 1 {
                    curStart += len + subGap
                } else if cIdx < pageClusters.count - 1 {
                    curStart += len + clusterGap
                } else {
                    curStart += len
                }
            }
        }

        let scopeIdSet = Set(orderedRebuiltPods.map(\.id))
        let slotIndices = pods.indices.filter { scopeIdSet.contains(pods[$0].id) }
        if slotIndices.count == orderedRebuiltPods.count {
            for (offset, slotIdx) in slotIndices.enumerated() {
                pods[slotIdx] = orderedRebuiltPods[offset]
            }
        } else {
            for idx in pods.indices {
                if let updated = updatedById[pods[idx].id] {
                    pods[idx] = updated
                }
            }
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    /// Resizes a standalone pod or Major Stack in Sculptor Mode against `totalHeight`,
    /// preserving 1:1 visual responsiveness even on crowded rails (`sumStandard >= netAvailable`)
    /// by borrowing/restoring slack proportionally across sibling clusters above their `minFloor`.
    public func sculptResizeCluster(
        anchorPodId: String,
        desiredVisualSpan: Double,
        totalHeight: Double
    ) {
        guard let anchorPod = pods.first(where: { $0.id == anchorPodId && $0.isEnabled }) else { return }
        let edge = anchorPod.edge
        let safeTotalH = max(totalHeight, 400.0)

        let pages = paginatedPods(for: edge, totalHeight: safeTotalH)
        guard let pageIdx = pages.firstIndex(where: { page in page.contains(where: { $0.id == anchorPodId }) }) else {
            return
        }
        let pagePods = pages[pageIdx]
        let clusters = clusterPods(pagePods)
        guard let targetIdx = clusters.firstIndex(where: { cl in cl.contains(where: { $0.id == anchorPodId }) }) else {
            return
        }

        let isSculptingRails = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
        let safeTop = isSculptingRails ? 72.0 : (pages.count > 1 ? 48.0 : 16.0)
        let safeBottom = pages.count > 1 ? (safeTotalH - 48.0) : (safeTotalH - 16.0)
        let availableH = max(safeBottom - safeTop, 160.0)
        let clusterGap = 8.0
        let totalClusterGaps = Double(max(clusters.count - 1, 0)) * clusterGap
        let netAvailable = max(availableH - totalClusterGaps, Double(clusters.count) * 24.0)
        let subGap = 3.0

        var standardSpans: [Double] = []
        var minFloors: [Double] = []
        var maxVisuals: [Double] = []
        for cluster in clusters {
            if cluster.count == 1 {
                let pod = cluster[0]
                let floor = standaloneMinimumRailHeight(for: pod.id)
                let maxVis = max(maxVisualHeight(for: pod.id, totalHeight: safeTotalH), floor)
                let span = min(max(pod.range.length * safeTotalH, floor), maxVis)
                standardSpans.append(span)
                minFloors.append(floor)
                maxVisuals.append(maxVis)
            } else {
                let totalSubGaps = Double(cluster.count - 1) * subGap
                let floor = max(96.0, Double(cluster.count) * 24.0)
                let sumSubLengths = cluster.reduce(0.0) { $0 + max($1.range.length * safeTotalH, 22.0) } + totalSubGaps
                let span = max(sumSubLengths, floor)
                let maxVis = max(cluster.reduce(0.0) { $0 + maxVisualHeight(for: $1.id, totalHeight: safeTotalH) } + totalSubGaps, span)
                standardSpans.append(span)
                minFloors.append(floor)
                maxVisuals.append(maxVis)
            }
        }

        let savedPage = currentRailPage(for: edge)
        let layoutItems: [ResolvedPodLayoutItem]
        if savedPage == pageIdx {
            layoutItems = resolvedPhysicalLayout(for: edge, totalHeight: safeTotalH)
        } else {
            setRailPage(pageIdx, for: edge)
            layoutItems = resolvedPhysicalLayout(for: edge, totalHeight: safeTotalH)
            setRailPage(savedPage, for: edge)
        }
        let itemById = Dictionary(layoutItems.map { ($0.pod.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentVisualSpans: [Double] = clusters.indices.map { cIdx in
            let cluster = clusters[cIdx]
            if let firstItem = itemById[cluster[0].id] {
                return cluster.count >= 2 ? firstItem.drawerSpanH : firstItem.spanH
            }
            return standardSpans[cIdx]
        }

        let sumFloors = minFloors.reduce(0.0, +)
        let effectiveMinFloors: [Double]
        if sumFloors > netAvailable && sumFloors > 0 {
            let floorScale = netAvailable / sumFloors
            effectiveMinFloors = clusters.indices.map { i in
                max(Double(clusters[i].count) * 20.0, minFloors[i] * floorScale)
            }
        } else {
            effectiveMinFloors = minFloors
        }

        let otherIndices = clusters.indices.filter { $0 != targetIdx }
        let otherFloorSum = otherIndices.reduce(0.0) { $0 + effectiveMinFloors[$1] }
        let maxTargetSpan = min(
            maxVisuals[targetIdx],
            max(netAvailable - otherFloorSum, effectiveMinFloors[targetIdx])
        )
        let clampedDesiredSpan = min(max(desiredVisualSpan, effectiveMinFloors[targetIdx]), maxTargetSpan)

        let sumStandardBefore = standardSpans.reduce(0.0, +)
        let sumVisualBefore = currentVisualSpans.reduce(0.0, +)
        let wasCrowded = sumStandardBefore >= (netAvailable - 0.5)
            || (sumVisualBefore - currentVisualSpans[targetIdx] + clampedDesiredSpan) > (netAvailable + 0.01)

        var newSpans = currentVisualSpans
        let oldVisualTarget = currentVisualSpans[targetIdx]
        let delta = clampedDesiredSpan - oldVisualTarget
        newSpans[targetIdx] = clampedDesiredSpan

        if wasCrowded {
            let newSum = newSpans.reduce(0.0, +)
            if newSum > netAvailable + 0.01 {
                let excess = newSum - netAvailable
                let totalOtherSlack = otherIndices.reduce(0.0) { $0 + max(newSpans[$1] - effectiveMinFloors[$1], 0.0) }
                if totalOtherSlack > 0.001 {
                    let shave = min(excess, totalOtherSlack)
                    for i in otherIndices {
                        let slack = max(newSpans[i] - effectiveMinFloors[i], 0.0)
                        if slack > 0 {
                            newSpans[i] -= shave * (slack / totalOtherSlack)
                        }
                    }
                }
            } else if delta < -0.01 {
                let compressedDeficits = otherIndices.map { i in
                    max(standardSpans[i] - newSpans[i], 0.0)
                }
                let totalDeficit = compressedDeficits.reduce(0.0, +)
                let freeRoom = max(netAvailable - newSum, 0.0)
                if totalDeficit > 0.001 && freeRoom > 0.001 {
                    let restore = min(min(-delta, freeRoom), totalDeficit)
                    for (offset, i) in otherIndices.enumerated() {
                        let deficit = compressedDeficits[offset]
                        if deficit > 0 {
                            newSpans[i] += restore * (deficit / totalDeficit)
                        }
                    }
                }
            }
        }

        let subGapRatio = subGap / safeTotalH
        let clusterGapRatio = clusterGap / safeTotalH

        func applyClusterSpan(_ cluster: [SlotPod], spanPt: Double, startRatio: Double) -> Double {
            if cluster.count == 1 {
                guard let idx = pods.firstIndex(where: { $0.id == cluster[0].id }) else { return startRatio }
                let lenRatio = max(spanPt / safeTotalH, 0.025)
                pods[idx].range = NormalizedRange(start: startRatio, length: lenRatio)
                pods[idx].minLength = min(pods[idx].minLength, 0.05)
                return startRatio + lenRatio
            } else {
                let totalSubGapsPt = Double(cluster.count - 1) * subGap
                let targetSubSumPt = max(spanPt - totalSubGapsPt, Double(cluster.count) * 22.0)
                let currentSubPts = cluster.map { max($0.range.length * safeTotalH, 22.0) }
                let currentSubSumPt = max(currentSubPts.reduce(0.0, +), 1.0)
                var subPts = currentSubPts.map { max($0 * (targetSubSumPt / currentSubSumPt), 22.0) }

                let clampedSum = subPts.reduce(0.0, +)
                if clampedSum > targetSubSumPt + 0.01 {
                    let over = clampedSum - targetSubSumPt
                    let slackIndices = subPts.indices.filter { subPts[$0] > 22.01 }
                    let totalSlack = slackIndices.reduce(0.0) { $0 + (subPts[$1] - 22.0) }
                    if totalSlack > 0.001 {
                        let cut = min(over, totalSlack)
                        for sIdx in slackIndices {
                            subPts[sIdx] -= cut * ((subPts[sIdx] - 22.0) / totalSlack)
                        }
                    }
                }

                var cur = startRatio
                for (offset, pod) in cluster.enumerated() {
                    guard let idx = pods.firstIndex(where: { $0.id == pod.id }) else { continue }
                    let lenRatio = max(subPts[offset] / safeTotalH, 22.0 / safeTotalH)
                    pods[idx].range = NormalizedRange(start: cur, length: lenRatio)
                    pods[idx].minLength = min(pods[idx].minLength, 0.04)
                    cur += lenRatio
                    if offset < cluster.count - 1 {
                        cur += subGapRatio
                    }
                }
                return cur
            }
        }

        let sumNew = newSpans.reduce(0.0, +)
        let isFullTrack = sumNew >= (netAvailable - 1.0)

        if isFullTrack {
            let baseStart = 0.02
            let targetEnd = 0.98
            let totalNormSpan = targetEnd - baseStart
            let totalClusterGapNorm = Double(max(clusters.count - 1, 0)) * clusterGapRatio
            let targetClusterNormSum = max(totalNormSpan - totalClusterGapNorm, 0.05)
            let targetPtSum = targetClusterNormSum * safeTotalH

            var writtenSpans = newSpans
            if targetPtSum > sumNew + 0.01 && sumNew > 0 {
                // Distribute Sculptor's top-deck height delta (`targetPtSum - sumNew`) so
                // persisted ranges span `[0.02 ... 0.98]` while `resolvedPhysicalLayout`'s
                // crowded compression inverts back to exact 1:1 `newSpans` inside Sculptor.
                let sumMinRequired = clusters.reduce(0.0) { acc, cluster in
                    if cluster.count == 1 {
                        return acc + Double(minimumDrawerHeight(for: cluster[0].id))
                    } else {
                        let hasManualResize = isSculptingRails || cluster.contains(where: { $0.minLength <= 0.06 })
                        return acc + (hasManualResize ? max(96.0, Double(cluster.count) * 24.0) : 155.0)
                    }
                }
                let useExtraSpaceWeights = (sumMinRequired <= netAvailable)
                var remaining = targetPtSum - sumNew
                for _ in 0..<clusters.count where remaining > 0.01 {
                    let growable = clusters.indices.filter { maxVisuals[$0] > writtenSpans[$0] + 0.01 }
                    guard !growable.isEmpty else { break }
                    let rawWeights = growable.map { idx -> Double in
                        if useExtraSpaceWeights {
                            return max(newSpans[idx] - effectiveMinFloors[idx], 0.0)
                        }
                        return max(newSpans[idx], 1.0)
                    }
                    let weightSum = rawWeights.reduce(0.0, +)
                    let effectiveWeights: [Double] = (weightSum > 0.001)
                        ? rawWeights
                        : growable.map { max(newSpans[$0], 1.0) }
                    let effectiveWeightSum = max(effectiveWeights.reduce(0.0, +), 0.0001)

                    var granted = 0.0
                    for (offset, idx) in growable.enumerated() {
                        let share = remaining * (effectiveWeights[offset] / effectiveWeightSum)
                        let room = max(maxVisuals[idx] - writtenSpans[idx], 0.0)
                        let deltaPt = min(share, room)
                        writtenSpans[idx] += deltaPt
                        granted += deltaPt
                    }
                    if granted <= 0.001 { break }
                    remaining -= granted
                }
            }

            var curStart = baseStart
            for cIdx in clusters.indices {
                let endRatio = applyClusterSpan(clusters[cIdx], spanPt: writtenSpans[cIdx], startRatio: curStart)
                curStart = endRatio + clusterGapRatio
            }
        } else if wasCrowded {
            let baseStart = min(max(clusters[0][0].range.start, 0.018), 0.02)
            var curStart = baseStart
            for cIdx in clusters.indices {
                let endRatio = applyClusterSpan(clusters[cIdx], spanPt: newSpans[cIdx], startRatio: curStart)
                curStart = endRatio + clusterGapRatio
            }
        } else {
            var clusterStarts = clusters.map { $0[0].range.start }
            let targetSpanRatio = newSpans[targetIdx] / safeTotalH
            let maxAllowedTargetStart = max(0.982 - targetSpanRatio, 0.018)
            if clusterStarts[targetIdx] > maxAllowedTargetStart {
                clusterStarts[targetIdx] = maxAllowedTargetStart
            }
            if targetIdx == clusters.count - 1 {
                let visualStart = itemById[clusters[targetIdx][0].id].map {
                    clusters[targetIdx].count >= 2 ? $0.drawerStartY : $0.startY
                } ?? (clusterStarts[targetIdx] * safeTotalH)
                if visualStart + newSpans[targetIdx] >= safeBottom - 1.0 {
                    let minAllowedStart: Double = (targetIdx > 0)
                        ? ((clusters[targetIdx - 1].map(\.range.end).max() ?? clusterStarts[targetIdx - 1]) + clusterGapRatio)
                        : 0.018
                    clusterStarts[targetIdx] = max(0.982 - targetSpanRatio, minAllowedStart)
                }
            }
            _ = applyClusterSpan(clusters[targetIdx], spanPt: newSpans[targetIdx], startRatio: clusterStarts[targetIdx])

            var prevEnd = clusterStarts[targetIdx] + targetSpanRatio
            for cIdx in (targetIdx + 1)..<clusters.count {
                let minStart = prevEnd + clusterGapRatio
                let cSpanRatio = newSpans[cIdx] / safeTotalH
                var needsApply = false
                if clusterStarts[cIdx] < minStart {
                    clusterStarts[cIdx] = minStart
                    needsApply = true
                }
                if cIdx == clusters.count - 1 {
                    let visualStart = max(
                        itemById[clusters[cIdx][0].id].map {
                            clusters[cIdx].count >= 2 ? $0.drawerStartY : $0.startY
                        } ?? (clusterStarts[cIdx] * safeTotalH),
                        minStart * safeTotalH
                    )
                    if visualStart + newSpans[cIdx] >= safeBottom - 1.0 {
                        let bottomSnapStart = max(0.982 - cSpanRatio, minStart)
                        if abs(clusterStarts[cIdx] - bottomSnapStart) > 0.0001 {
                            clusterStarts[cIdx] = bottomSnapStart
                            needsApply = true
                        }
                    }
                }
                if needsApply {
                    _ = applyClusterSpan(clusters[cIdx], spanPt: newSpans[cIdx], startRatio: clusterStarts[cIdx])
                }
                prevEnd = clusterStarts[cIdx] + cSpanRatio
            }
        }

        invalidateLayoutCache()
        scheduleSavePersistentState()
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
        let refH = layoutCache.lastKnownTotalHeight[edge] ?? max(Double(availableScreenHeight(for: edge)), 600.0)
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


    // MARK: - Auto-Layout, Mounting & Range Solving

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

            let safeStart = 0.02
            let safeTotalSpan = 0.96
            let gap = min(8.0 / screenH, 0.015)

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
        }
        removeExternalDecomposedStates(for: orphanIds)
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

}
