// Sources/PurahCore/Store/PurahWorkspaceStore+Layout.swift
import Foundation
import AppKit

/// Non-observable hot-path cache backing `PurahWorkspaceStore`'s pagination,
/// breathing-mode, and resolved physical layout solvers.
@MainActor
final class PurahLayoutCache {
    struct BreathingCacheKey: Equatable {
        let revision: UInt64
        let height: Double
        let isDynamicBreathingEnabled: Bool
        let isSculptingRails: Bool
        let page: Int
    }

    struct BreathingCacheEntry {
        let key: BreathingCacheKey
        let isActive: Bool
    }

    struct PaginationCacheKey: Hashable {
        let revision: UInt64
        let height: Double
        let isDynamicBreathingEnabled: Bool
        let isSculptingRails: Bool
    }

    struct PaginationCacheEntry {
        let key: PaginationCacheKey
        let pages: [[SlotPod]]
    }

    struct LayoutCacheKey: Hashable {
        let revision: UInt64
        let height: Double
        let isDynamicBreathingEnabled: Bool
        /// Sculpting changes the top inset and every minimum floor, so a layout
        /// computed for one sub-mode must never be served for the other.
        let isSculptingRails: Bool
        let hoveredPodId: String?
        let activePodId: String?
        let activeItemId: String?
        let pinnedRevision: UInt64
        let page: Int
    }

    struct LayoutCacheEntry {
        let key: LayoutCacheKey
        let items: [ResolvedPodLayoutItem]
    }

    var revision: UInt64 = 0
    var lastKnownTotalHeight: [MountEdge: Double] = [:]
    var lastCapacityAlertTime: Date?
    var cachedBreathingStates: [MountEdge: BreathingCacheEntry] = [:]
    var cachedPaginatedPods: [MountEdge: PaginationCacheEntry] = [:]
    var cachedResolvedLayouts: [MountEdge: LayoutCacheEntry] = [:]
}

/// Drawer width/height budgets, rail capacity calculations, pagination, and
/// physical layout resolution.
extension PurahWorkspaceStore {
    /// Registers read-only `@Observable` property dependencies for layout solvers
    /// **before** consulting the `@ObservationIgnored` `layoutCache`.
    ///
    /// Without this, a SwiftUI view whose call hits a warm `layoutCache` (for
    /// example `LiveRailSculptorStripView` after `PassThroughHostingView` or a
    /// parent view pre-warmed the cache) returns early without reading `pods`
    /// or other observable layout inputs, leaving SwiftUI unsubscribed to
    /// subsequent layout mutations.
    private func registerLayoutObservationDependencies(
        for edge: MountEdge? = nil,
        includeDrawerInteraction: Bool = false
    ) {
        _ = pods
        _ = isDynamicBreathingEnabled
        _ = isLiveRailEditingMode
        _ = isRehearsingBreathingInSculptor
        _ = railBarWidth
        _ = customPodWidths
        _ = externalDecomposedSnapshot
        _ = displayTargetMode
        _ = mediaDisplay.pluginStorageRevision
        switch edge {
        case .left:
            _ = leftRailPage
        case .right:
            _ = rightRailPage
        case nil:
            _ = leftRailPage
            _ = rightRailPage
        }
        if includeDrawerInteraction {
            _ = hoveredPodId
            _ = activeDrawerPodId
            _ = activeDrawerItemId
            _ = pinnedDrawerItemIds
        }
    }

    /// Monotonic revision for layout-affecting state. Package-visible so the
    /// hosting view can use it as an O(1) cache key instead of re-solving the
    /// pagination/layout on every cursor move.
    package var layoutRevision: UInt64 {
        registerLayoutObservationDependencies()
        return layoutCache.revision
    }

    public func defaultDrawerWidth(forPodId podId: String, baseWidth: Double = 290.0) -> CGFloat {
        if !podId.isEmpty,
           let provider = capabilityProvider(for: podId),
           let pluginAdaptiveWidth = provider.adaptiveDrawerWidth(store: self) {
            return min(max(pluginAdaptiveWidth, PurahDrawerWidthBounds.structuralMinimum), PurahDrawerWidthBounds.canvasMaximum)
        }
        if !podId.isEmpty,
           let pod = pods.first(where: { $0.id == podId }),
           pod.drawerWidth > 0 {
            return min(max(CGFloat(pod.drawerWidth), PurahDrawerWidthBounds.structuralMinimum), PurahDrawerWidthBounds.canvasMaximum)
        }
        return min(max(CGFloat(baseWidth), PurahDrawerWidthBounds.structuralMinimum), PurahDrawerWidthBounds.canvasMaximum)
    }

    public func drawerWidthBounds(forPodId podId: String, baseWidth: Double = 290.0) -> PurahDrawerWidthBounds {
        let resolvedDefault = defaultDrawerWidth(forPodId: podId, baseWidth: baseWidth)
        if !podId.isEmpty,
           let provider = capabilityProvider(for: podId),
           let declared = provider.drawerWidthBounds(store: self) {
            return PurahDrawerWidthBounds.resolve(
                declaredMinimum: declared.minimum,
                declaredMaximum: declared.maximum,
                defaultWidth: resolvedDefault
            )
        }
        return PurahDrawerWidthBounds.resolve(
            declaredMinimum: nil,
            declaredMaximum: nil,
            defaultWidth: resolvedDefault
        )
    }

    public func setCustomPodWidth(_ width: Double?, forPodId podId: String) {
        guard !podId.isEmpty else { return }
        if let width, width.isFinite {
            let clamped = Double(drawerWidthBounds(forPodId: podId).clamped(CGFloat(width)))
            customPodWidths[podId] = clamped
        } else {
            customPodWidths.removeValue(forKey: podId)
        }
        invalidateLayoutCache()
        savePersistentState()
    }

    public func resetCustomPodWidth(forPodId podId: String) {
        setCustomPodWidth(nil, forPodId: podId)
    }

    public func effectiveDrawerWidth(for text: String = "", baseWidth: Double = 290.0, podId: String = "") -> CGFloat {
        let resolvedPodId: String = {
            if !podId.isEmpty { return podId }
            let lower = text.lowercased()
            if let matched = pods.first(where: { lower.contains($0.id.lowercased()) || lower.contains($0.name.lowercased()) }) {
                return matched.id
            }
            return ""
        }()

        if !resolvedPodId.isEmpty, let custom = customPodWidths[resolvedPodId] {
            return drawerWidthBounds(forPodId: resolvedPodId, baseWidth: baseWidth).clamped(CGFloat(custom))
        }

        if !resolvedPodId.isEmpty,
           let provider = capabilityProvider(for: resolvedPodId),
           let pluginAdaptiveWidth = provider.adaptiveDrawerWidth(store: self) {
            return drawerWidthBounds(forPodId: resolvedPodId, baseWidth: baseWidth).clamped(pluginAdaptiveWidth)
        }

        let charCount = text.count
        let textBonus = Double(charCount) * 5.0
        let extraOffset = max(baseWidth - 280.0, 0.0)
        let calculated = 230.0 + textBonus + extraOffset
        let clamped = min(max(calculated, 230.0 + extraOffset), 330.0)
        return CGFloat(clamped)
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
        let targetScreen = DisplaySelector.selectScreen(
            from: screens,
            mode: displayTargetMode,
            cursorPoint: nil,
            activeDisplayID: nil,
            mainScreen: NSScreen.main
        )
        guard let screen = targetScreen else { return 980.0 }
        return max(screen.visibleFrame.height, 600.0)
    }

    public func capacityRatio(for edge: MountEdge) -> Double {
        let avail = availableScreenHeight(for: edge)
        guard avail > 0 else { return 0.0 }
        let required = totalRequiredHeight(for: edge)
        return Double(required / avail)
    }


    public func isBreathingActive(for edge: MountEdge, totalHeight: Double? = nil) -> Bool {
        registerLayoutObservationDependencies(for: edge)
        guard (!isLiveRailEditingMode || isRehearsingBreathingInSculptor) && isDynamicBreathingEnabled else { return false }
        let refH = totalHeight ?? layoutCache.lastKnownTotalHeight[edge] ?? max(Double(availableScreenHeight(for: edge)), 600.0)
        let isSculptingRails = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
        let curRailPage = currentRailPage(for: edge)
        let cacheKey = PurahLayoutCache.BreathingCacheKey(
            revision: layoutCache.revision,
            height: (refH * 2.0).rounded() / 2.0,
            isDynamicBreathingEnabled: isDynamicBreathingEnabled,
            isSculptingRails: isSculptingRails,
            page: curRailPage
        )
        if let cached = layoutCache.cachedBreathingStates[edge], cached.key == cacheKey {
            return cached.isActive
        }

        let pages = paginatedPods(for: edge, totalHeight: refH)
        guard !pages.isEmpty else {
            layoutCache.cachedBreathingStates[edge] = PurahLayoutCache.BreathingCacheEntry(key: cacheKey, isActive: false)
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
        layoutCache.cachedBreathingStates[edge] = PurahLayoutCache.BreathingCacheEntry(key: cacheKey, isActive: active)
        return active
    }


    public func notifyCapacityWarningIfNeeded() {
        let now = Date()
        if !Self.isTestingEnvironment, let last = layoutCache.lastCapacityAlertTime, now.timeIntervalSince(last) < 6.0 {
            return
        }
        for edge in [MountEdge.left, MountEdge.right] {
            let screenH = max(Double(availableScreenHeight(for: edge)), 600.0)
            let pages = paginatedPods(for: edge, totalHeight: screenH)
            if pages.count > 1 {
                layoutCache.lastCapacityAlertTime = now
                DiagnosticLogger.shared.warn("Store", "Page overflow toast triggered for edge=\(edge)")
                onCapacityWarningToast?("layout.toast.pageOverflow".localized)
                return
            } else if isBreathingActive(for: edge, totalHeight: screenH) {
                layoutCache.lastCapacityAlertTime = now
                DiagnosticLogger.shared.info("Store", "Dynamic breathing mode toast triggered for edge=\(edge)")
                onCapacityWarningToast?("layout.toast.breathingActivated".localized)
                return
            }
        }
    }


    public func isPodDecomposed(_ id: String) -> Bool {
        if isInSharedMajorPod(podId: id) { return false }
        return capabilityProvider(for: id)?.isDecomposed(store: self) ?? false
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


    public func paginatedPods(for edge: MountEdge, totalHeight: Double) -> [[SlotPod]] {
        registerLayoutObservationDependencies(for: edge)
        layoutCache.lastKnownTotalHeight[edge] = totalHeight
        let isSculpting = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
        let key = PurahLayoutCache.PaginationCacheKey(
            revision: layoutCache.revision,
            height: (totalHeight * 2.0).rounded() / 2.0,
            isDynamicBreathingEnabled: isDynamicBreathingEnabled,
            isSculptingRails: isSculpting
        )

        if let cached = layoutCache.cachedPaginatedPods[edge],
           cached.key == key {
            return cached.pages
        }

        let enabledPods = pods.filter { $0.edge == edge && $0.isEnabled }
        guard !enabledPods.isEmpty else {
            layoutCache.cachedPaginatedPods[edge] = PurahLayoutCache.PaginationCacheEntry(key: key, pages: [])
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

        layoutCache.cachedPaginatedPods[edge] = PurahLayoutCache.PaginationCacheEntry(
            key: key,
            pages: pages
        )
        return pages
    }


    public func invalidateLayoutCache() {
        layoutCache.revision &+= 1
        layoutCache.cachedResolvedLayouts.removeAll()
        layoutCache.cachedPaginatedPods.removeAll()
        layoutCache.cachedBreathingStates.removeAll()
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
    /// Returns `true` when a multi-cluster page is contiguous from top-snap
    /// (`<= 0.022`) to bottom-snap (`>= 0.978`) with no explicit sculpted inter-cluster
    /// gap (`> 0.028`), OR when a top-snapped rail already fills 100% of Live Rail
    /// Sculptor's usable track (`safeTop = 72`, `safeBottom = totalHeight - 16/48`)
    /// so already-persisted Sculptor-full rails stretch cleanly to `safeBottom` in
    /// Normal Mode. Pages with user-sculpted whitespace preserve their exact
    /// positions and spans in Normal Mode instead of being stretched to fill.
    func shouldAutoFillClusterPage(
        _ clusters: [[SlotPod]],
        totalHeight: Double? = nil,
        isPaged: Bool = false
    ) -> Bool {
        guard clusters.count > 1,
              let firstPod = clusters.first?.first,
              let lastCluster = clusters.last,
              let lastPod = lastCluster.last else {
            return false
        }
        guard firstPod.range.start <= 0.022 else { return false }

        let lastEnd = lastCluster.map(\.range.end).max() ?? lastPod.range.end
        let hasNoExplicitInterClusterGap: Bool = {
            for idx in 1..<clusters.count {
                let prevEnd = clusters[idx - 1].map(\.range.end).max() ?? clusters[idx - 1].last!.range.end
                let nextStart = clusters[idx][0].range.start
                if (nextStart - prevEnd) > 0.028 {
                    return false
                }
            }
            return true
        }()

        if lastEnd >= 0.978 && hasNoExplicitInterClusterGap {
            return true
        }

        // Self-heal rails sculpted to 100% of Live Rail Sculptor's usable track
        // (`totalHeight - 88` single-page / `totalHeight - 120` multi-page) where
        // Sculptor's 72pt top deck header left `lastEnd ≈ 0.938` (or a ~56pt
        // normalized gap between top/bottom snaps) even though zero whitespace
        // existed in Sculptor.
        if let totalHeight, totalHeight > 0 {
            let sculptSafeTop = 72.0
            let sculptSafeBottom = isPaged ? (totalHeight - 48.0) : (totalHeight - 16.0)
            let sculptAvailableH = max(sculptSafeBottom - sculptSafeTop, 160.0)
            let clusterGap = 8.0
            let subGap = 3.0
            let totalClusterGaps = Double(clusters.count - 1) * clusterGap
            let sculptedTotalH = clusters.reduce(totalClusterGaps) { acc, cluster in
                if cluster.count == 1 {
                    let pod = cluster[0]
                    let isShortened = pod.minLength <= 0.06
                        && (pod.range.length * totalHeight < Double(minimumDrawerHeight(for: pod.id)) - 1.0)
                    let minFloor = isShortened
                        ? standaloneMinimumRailHeight(for: pod.id)
                        : Double(minimumDrawerHeight(for: pod.id))
                    let maxVis = maxVisualHeight(for: pod.id, totalHeight: totalHeight)
                    let span = min(max(pod.range.length * totalHeight, minFloor), max(maxVis, minFloor))
                    return acc + span
                } else {
                    let totalSubGaps = Double(cluster.count - 1) * subGap
                    let sumSubLengths = cluster.reduce(0.0) { $0 + max($1.range.length * totalHeight, 22.0) } + totalSubGaps
                    let hasManualResize = cluster.contains(where: {
                        $0.minLength <= 0.06 && ($0.range.length * totalHeight < Double(minimumDrawerHeight(for: $0.id)) - 1.0)
                    })
                    let clusterMinFloor = hasManualResize ? max(96.0, Double(cluster.count) * 24.0) : 155.0
                    return acc + max(sumSubLengths, clusterMinFloor)
                }
            }
            if sculptedTotalH >= (sculptAvailableH - 2.0) && (hasNoExplicitInterClusterGap || lastEnd >= 0.978) {
                return true
            }
        }

        return false
    }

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
        registerLayoutObservationDependencies(for: edge, includeDrawerInteraction: true)
        layoutCache.lastKnownTotalHeight[edge] = totalHeight
        let curPage = currentRailPage(for: edge)
        let isSculptingRails = isLiveRailEditingMode && !isRehearsingBreathingInSculptor
        let key = PurahLayoutCache.LayoutCacheKey(
            revision: layoutCache.revision,
            height: (totalHeight * 2.0).rounded() / 2.0,
            isDynamicBreathingEnabled: isDynamicBreathingEnabled,
            isSculptingRails: isSculptingRails,
            hoveredPodId: hoveredPodId,
            activePodId: activeDrawerPodId,
            activeItemId: activeDrawerItemId,
            pinnedRevision: drawerState.pinnedRevision,
            page: curPage
        )

        if let cached = layoutCache.cachedResolvedLayouts[edge],
           cached.key == key {
            return cached.items
        }

        let pages = paginatedPods(for: edge, totalHeight: totalHeight)
        guard !pages.isEmpty else {
            layoutCache.cachedResolvedLayouts[edge] = PurahLayoutCache.LayoutCacheEntry(key: key, items: [])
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
            } else if clusters.count > 1 && !isSculptingRails && shouldAutoFillClusterPage(clusters, totalHeight: totalHeight, isPaged: pages.count > 1) {
                // Contiguous auto-laid-out rail (snapped to both top & bottom with no
                // sculpted gaps): distribute residual slack proportionally so the rail
                // fills `[safeTop, safeBottom]` edge-to-edge cleanly.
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
                    let firstPod = clusters[cIdx][0]
                    let desired = (firstPod.range.start <= 0.022)
                        ? safeTop
                        : (firstPod.range.start * totalHeight)
                    let startY = max(desired, curY)
                    clusterStartYs[cIdx] = startY
                    curY = startY + clusterSpans[cIdx] + clusterGap
                }
                if let lastCluster = clusters.last {
                    let lastIdx = clusters.count - 1
                    let lastEnd = lastCluster.map(\.range.end).max() ?? lastCluster.last!.range.end
                    if lastEnd >= 0.978 {
                        if lastIdx == 0 && lastCluster[0].range.start <= 0.022 {
                            let targetSpan = max(safeBottom - safeTop, clusterSpans[0])
                            clusterSpans[0] = min(targetSpan, clusterMaxVisuals[0])
                            clusterStartYs[0] = safeTop
                        } else {
                            let minAllowedStart = (lastIdx == 0)
                                ? safeTop
                                : (clusterStartYs[lastIdx - 1] + clusterSpans[lastIdx - 1] + clusterGap)
                            let snappedStart = safeBottom - clusterSpans[lastIdx]
                            if snappedStart >= minAllowedStart {
                                clusterStartYs[lastIdx] = snappedStart
                            }
                        }
                    }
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

        layoutCache.cachedResolvedLayouts[edge] = PurahLayoutCache.LayoutCacheEntry(key: key, items: result)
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

}
