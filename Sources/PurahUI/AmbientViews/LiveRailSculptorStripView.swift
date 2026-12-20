// Sources/PurahUI/AmbientViews/LiveRailSculptorStripView.swift
import SwiftUI
import AppKit
import PurahCore

/// Localized fallback chip titles and onboarding sample chips for decomposed
/// pod previews in the Live Rail Sculptor strip.
@MainActor
public enum SculptorChipPreviewCatalog {
    public struct SampleChip: Equatable, Sendable {
        public let icon: String
        public let label: String

        public init(icon: String, label: String) {
            self.icon = icon
            self.label = label
        }
    }

    /// Concise fallback titles shown when a decomposed plugin has no live stepped
    /// items yet (for example before first data sync).
    public static func fallbackChipTitles(forPodId podId: String, podName: String) -> [String] {
        switch podId {
        case "vitals":
            return [
                "CPU",
                "RAM",
                SettingsUXCopy.text("sculptor.chip.power", "PWR")
            ]
        case "scripts":
            return [
                SettingsUXCopy.text("sculptor.chip.run", "RUN"),
                SettingsUXCopy.text("sculptor.chip.kill", "STOP"),
                SettingsUXCopy.text("sculptor.chip.clean", "CLEAN")
            ]
        case "clipboard":
            return [
                SettingsUXCopy.format("sculptor.chip.clipItem", "CLIP %d", 1),
                SettingsUXCopy.format("sculptor.chip.clipItem", "CLIP %d", 2)
            ]
        case "ai":
            return [
                SettingsUXCopy.text("sculptor.chip.chat", "CHAT"),
                SettingsUXCopy.text("sculptor.chip.agent", "AGENT")
            ]
        default:
            return [podName]
        }
    }

    /// Illustrative sample chips rendered only during the onboarding
    /// decomposition walkthrough.
    public static func onboardingSampleChips(forPodId podId: String) -> [SampleChip] {
        switch podId {
        case "vitals":
            let pwr = SettingsUXCopy.text("sculptor.chip.power", "PWR")
            return [
                SampleChip(icon: "cpu", label: "CPU 24%"),
                SampleChip(icon: "memorychip", label: "RAM 62%"),
                SampleChip(icon: "network", label: "1.2 MB/s"),
                SampleChip(icon: "battery.100", label: "\(pwr) 98%")
            ]
        case "scripts":
            return [
                SampleChip(icon: "bolt.fill", label: SettingsUXCopy.text("sculptor.sample.flushDns", "Flush DNS")),
                SampleChip(icon: "trash", label: SettingsUXCopy.text("sculptor.sample.emptyTrash", "Empty Trash")),
                SampleChip(icon: "moon", label: SettingsUXCopy.text("sculptor.sample.darkMode", "Dark Mode")),
                SampleChip(icon: "arrow.clockwise", label: SettingsUXCopy.text("sculptor.sample.restartDock", "Restart Dock"))
            ]
        case "clipboard":
            return (1...4).map { idx in
                SampleChip(
                    icon: "doc.on.doc",
                    label: SettingsUXCopy.format("sculptor.sample.snippet", "Snippet %d", idx)
                )
            }
        case "calendar":
            return [
                SampleChip(icon: "calendar", label: SettingsUXCopy.text("sculptor.sample.sync", "10:00 Sync")),
                SampleChip(icon: "calendar", label: SettingsUXCopy.text("sculptor.sample.review", "14:30 Review")),
                SampleChip(icon: "calendar", label: SettingsUXCopy.text("sculptor.sample.oneOnOne", "16:00 1-on-1")),
                SampleChip(icon: "calendar", label: SettingsUXCopy.text("sculptor.sample.standup", "17:30 Standup"))
            ]
        default:
            return [
                SampleChip(icon: "bubble.left", label: SettingsUXCopy.format("sculptor.sample.prompt", "Prompt %d", 1)),
                SampleChip(icon: "cpu", label: SettingsUXCopy.text("sculptor.chip.agent", "AGENT")),
                SampleChip(icon: "bolt.fill", label: SettingsUXCopy.text("sculptor.sample.quickChat", "Quick Chat")),
                SampleChip(icon: "folder", label: SettingsUXCopy.text("sculptor.sample.context", "Context"))
            ]
        }
    }
}

public enum OnboardingStackRole: Sendable {
    case none
    case target
    case source
}

enum SculptSnapKind: Equatable, Sendable {
    case topEdge
    case bottomEdge
    case neighborKiss(clusterId: String, guideY: Double)
    case free
}

enum SculptNeighborEdge: Equatable, Sendable {
    case belowNeighbor(neighborNormEnd: Double)
    case aboveNeighbor(neighborNormStart: Double)
}

struct SculptMagneticSnapResult: Sendable {
    let snappedTopY: Double
    let snapGuideY: CGFloat?
    let kind: SculptSnapKind
    let neighborEdge: SculptNeighborEdge?

    init(
        snappedTopY: Double,
        snapGuideY: CGFloat?,
        kind: SculptSnapKind,
        neighborEdge: SculptNeighborEdge? = nil
    ) {
        self.snappedTopY = snappedTopY
        self.snapGuideY = snapGuideY
        self.kind = kind
        self.neighborEdge = neighborEdge
    }
}

enum SculptMagneticSnapEngine {
    static let edgeSnapThreshold: Double = 14.0
    static let neighborKissThreshold: Double = 14.0
    static let clusterGap: Double = 8.0

    static func resolve(
        proposedTopY: Double,
        spanH: Double,
        safeTop: Double,
        safeBottom: Double,
        otherClusters: [SculptRailCluster],
        isStackHovering: Bool
    ) -> SculptMagneticSnapResult {
        let clampedFreeTop = min(max(proposedTopY, safeTop), max(safeBottom - spanH, safeTop))
        guard !isStackHovering else {
            return SculptMagneticSnapResult(snappedTopY: proposedTopY, snapGuideY: nil, kind: .free)
        }

        let proposedBottomY = proposedTopY + spanH

        // 1. Top Edge Magnetic Snap
        if abs(proposedTopY - safeTop) <= edgeSnapThreshold {
            return SculptMagneticSnapResult(
                snappedTopY: safeTop,
                snapGuideY: CGFloat(safeTop),
                kind: .topEdge
            )
        }

        // 2. Bottom Edge Magnetic Snap
        if abs(proposedBottomY - safeBottom) <= edgeSnapThreshold {
            return SculptMagneticSnapResult(
                snappedTopY: max(safeBottom - spanH, safeTop),
                snapGuideY: CGFloat(safeBottom),
                kind: .bottomEdge
            )
        }

        // 3. Neighbor Kiss Magnetic Snap (within ±14pt of 8pt gap, including up to 6pt overlap)
        var bestNeighbor: (dist: Double, topY: Double, guideY: Double, clusterId: String, neighborEdge: SculptNeighborEdge?)? = nil
        for other in otherClusters {
            let otherTop = other.drawerStartY
            let otherBottom = other.drawerStartY + other.drawerSpanH

            // Snapping immediately below `other`
            let targetBelowTop = otherBottom + clusterGap
            let distBelow = abs(proposedTopY - targetBelowTop)
            if distBelow <= neighborKissThreshold,
               targetBelowTop >= safeTop - 1.0,
               targetBelowTop + spanH <= safeBottom + 1.0 {
                if bestNeighbor == nil || distBelow < bestNeighbor!.dist {
                    let otherNormEnd = other.items.map(\.pod.range.end).max()
                    bestNeighbor = (
                        dist: distBelow,
                        topY: min(max(targetBelowTop, safeTop), max(safeBottom - spanH, safeTop)),
                        guideY: otherBottom + (clusterGap * 0.5),
                        clusterId: other.id,
                        neighborEdge: otherNormEnd.map { .belowNeighbor(neighborNormEnd: $0) }
                    )
                }
            }

            // Snapping immediately above `other`
            let distAbove = abs((proposedBottomY + clusterGap) - otherTop)
            let targetAboveTop = otherTop - clusterGap - spanH
            if distAbove <= neighborKissThreshold,
               targetAboveTop >= safeTop - 1.0,
               targetAboveTop + spanH <= safeBottom + 1.0 {
                if bestNeighbor == nil || distAbove < bestNeighbor!.dist {
                    let otherNormStart = other.items.map(\.pod.range.start).min()
                    bestNeighbor = (
                        dist: distAbove,
                        topY: min(max(targetAboveTop, safeTop), max(safeBottom - spanH, safeTop)),
                        guideY: otherTop - (clusterGap * 0.5),
                        clusterId: other.id,
                        neighborEdge: otherNormStart.map { .aboveNeighbor(neighborNormStart: $0) }
                    )
                }
            }
        }

        if let match = bestNeighbor {
            return SculptMagneticSnapResult(
                snappedTopY: match.topY,
                snapGuideY: CGFloat(match.guideY),
                kind: .neighborKiss(clusterId: match.clusterId, guideY: match.guideY),
                neighborEdge: match.neighborEdge
            )
        }

        // 4. Free Placement
        return SculptMagneticSnapResult(
            snappedTopY: clampedFreeTop,
            snapGuideY: nil,
            kind: .free
        )
    }

    /// Converts a resolved visual snap/free placement into a normalized `start`
    /// that matches `PurahWorkspaceStore.resolvedPhysicalLayout` sentinels across
    /// `[0.018 ... 0.982]` without leaking Sculptor's `72pt` top deck inset into
    /// `.neighborKiss` gaps or blocking bottom-kiss ranges at `0.976`.
    static func normalizedStart(
        for snap: SculptMagneticSnapResult,
        totalNormSpan: Double,
        safeHeight: Double,
        safeTop: Double = 72.0,
        safeBottom: Double? = nil
    ) -> Double {
        let safeH = max(safeHeight, 1.0)
        let resolvedBottom = safeBottom ?? (safeH - 16.0)
        let usableTrack = max(resolvedBottom - safeTop, 1.0)
        let normTop = 0.018
        let normBottom = 0.982
        let normTrack = normBottom - normTop // 0.964

        switch snap.kind {
        case .topEdge:
            return normTop
        case .bottomEdge:
            return max(normBottom - totalNormSpan, normTop)
        case .neighborKiss:
            let maxSnapStart = max(normBottom - totalNormSpan, normTop)
            let gapNorm = min(max((clusterGap / usableTrack) * normTrack, 0.008), 0.024)
            if let neighborEdge = snap.neighborEdge {
                switch neighborEdge {
                case .belowNeighbor(let neighborNormEnd):
                    let raw = neighborNormEnd + gapNorm
                    return min(max(raw, normTop), maxSnapStart)
                case .aboveNeighbor(let neighborNormStart):
                    let raw = neighborNormStart - gapNorm - totalNormSpan
                    return min(max(raw, normTop), maxSnapStart)
                }
            }
            let trackRatio = min(max((snap.snappedTopY - safeTop) / usableTrack, 0.0), 1.0)
            let raw = normTop + trackRatio * normTrack
            return min(max(raw, normTop), maxSnapStart)
        case .free:
            let raw = snap.snappedTopY / safeH
            let maxFreeStart = max(0.976 - totalNormSpan, 0.024)
            return min(max(raw, 0.024), maxFreeStart)
        }
    }
}

@MainActor
enum SculptorPodContextMenu {
    static func railDirectionName(for edge: MountEdge) -> String {
        (edge == .left ? "sculptor.rail.left" : "sculptor.rail.right").localized
    }

    static func pageEntries(
        for pod: SlotPod,
        maxPage: Int,
        store: PurahWorkspaceStore
    ) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = (0..<maxPage).map { pageIndex in
            .item(PurahDropdownItem(
                id: "page-\(pageIndex)",
                title: String(format: "sculptor.pageNumber".localized, pageIndex + 1),
                isSelected: pod.pageIndex == pageIndex,
                action: {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.setPodPage(id: pod.id, pageIndex: pageIndex)
                        store.triggerControlHaptic(.alignment)
                    }
                }
            ))
        }
        entries.append(.separator("page-new"))
        entries.append(.item(PurahDropdownItem(
            id: "page-new-\(maxPage)",
            title: String(format: "sculptor.newPage".localized, maxPage + 1),
            showsCheckmark: false,
            action: {
                withAnimation(PurahMotionPolicy.surface) {
                    store.setPodPage(id: pod.id, pageIndex: maxPage)
                    store.triggerControlHaptic(.alignment)
                }
            }
        )))
        return entries
    }

    static func entries(
        for pod: SlotPod,
        edge: MountEdge,
        pageCount: Int,
        isStacked: Bool,
        store: PurahWorkspaceStore
    ) -> [PurahDropdownEntry] {
        var items: [PurahDropdownEntry] = []

        if !isStacked && store.hasGapAbove(id: pod.id) {
            items.append(.item(PurahDropdownItem(
                id: "sculpt-snap-neighbor",
                title: "sculptor.contextMenu.snapToNeighbor".localized,
                systemImage: "arrow.down.to.line",
                showsCheckmark: false,
                action: {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.snapPod(id: pod.id, to: .predecessor)
                        store.triggerControlHaptic(.alignment)
                    }
                }
            )))
        }

        if !isStacked {
            items.append(.item(PurahDropdownItem(
                id: "sculpt-fill-space",
                title: "sculptor.contextMenu.fillSpace".localized,
                systemImage: "arrow.up.and.down",
                showsCheckmark: false,
                action: {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.fillRail(podId: pod.id)
                        store.triggerControlHaptic(.alignment)
                    }
                }
            )))
        }

        let isDecomposable = PluginRegistry.shared.plugin(for: pod.id)?
            .supportedDrawerModes.contains(.stepped) ?? false
        if isDecomposable && !isStacked {
            let isDecomp = store.isPodDecomposed(pod.id)
            items.append(.item(PurahDropdownItem(
                id: "sculpt-toggle-decompose",
                title: isDecomp
                    ? "sculptor.contextMenu.switchToBar".localized
                    : "sculptor.contextMenu.switchToChips".localized,
                systemImage: isDecomp ? "rectangle.portrait.fill" : "rectangle.grid.1x2.fill",
                showsCheckmark: false,
                action: {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.togglePodDecomposedInSculptor(podId: pod.id)
                        store.triggerControlHaptic(.levelChange)
                    }
                }
            )))
        }

        if isStacked || pod.majorGroupId != nil {
            items.append(.item(PurahDropdownItem(
                id: "sculpt-unstack",
                title: "sculptor.contextMenu.unstack".localized,
                systemImage: "scissors",
                showsCheckmark: false,
                action: {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.splitPodFromMajorGroup(id: pod.id)
                        store.triggerControlHaptic(.alignment)
                    }
                }
            )))
        } else if store.canMergePodWithNext(id: pod.id) {
            items.append(.item(PurahDropdownItem(
                id: "sculpt-stack-below",
                title: "help.stackWithBelow".localized,
                systemImage: "square.stack.3d.up",
                showsCheckmark: false,
                action: {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.mergePodWithNext(id: pod.id)
                        store.triggerControlHaptic(.alignment)
                    }
                }
            )))
        }

        if !items.isEmpty {
            items.append(.separator("sculpt-rail-transfer"))
        }

        let oppositeEdge: MountEdge = edge == .left ? .right : .left
        items.append(.item(PurahDropdownItem(
            id: "sculpt-move-opposite-rail",
            title: String(
                format: "help.moveOtherRail".localized,
                pod.name,
                railDirectionName(for: oppositeEdge)
            ),
            systemImage: "arrow.left.arrow.right",
            showsCheckmark: false,
            action: {
                withAnimation(PurahMotionPolicy.surface) {
                    if pod.majorGroupId != nil {
                        store.splitPodFromMajorGroup(id: pod.id)
                    }
                    store.movePod(id: pod.id, to: oppositeEdge)
                    store.triggerControlHaptic(.alignment)
                }
            }
        )))

        let maxPage = max(pageCount, pod.pageIndex + 1)
        items.append(.item(PurahDropdownItem(
            id: "sculpt-move-to-page",
            title: "help.moveToPage".localized,
            systemImage: "rectangle.stack",
            showsCheckmark: false,
            children: pageEntries(for: pod, maxPage: maxPage, store: store)
        )))

        items.append(.separator("sculpt-settings-unmount"))

        items.append(.item(PurahDropdownItem(
            id: "sculpt-open-settings",
            title: String(format: "contextMenu.configure".localized, pod.name),
            systemImage: "gearshape",
            showsCheckmark: false,
            action: {
                store.setLiveRailEditingMode(false)
                store.openPluginSettings(id: pod.id)
            }
        )))

        items.append(.item(PurahDropdownItem(
            id: "sculpt-unmount",
            title: "contextMenu.unmountFromRail".localized,
            systemImage: "xmark.circle",
            isDestructive: true,
            showsCheckmark: false,
            action: {
                withAnimation(PurahMotionPolicy.surface) {
                    store.unmountPod(id: pod.id)
                    store.triggerControlHaptic(.alignment)
                }
            }
        )))

        return items
    }
}

public struct SculptRailCluster: Identifiable {
    public let id: String
    public let groupId: String?
    public let items: [ResolvedPodLayoutItem]

    public var pods: [SlotPod] {
        items.map(\.pod)
    }

    public var isSharedMajorCluster: Bool {
        groupId != nil && items.count >= 2
    }

    public var drawerStartY: Double {
        guard let first = items.first else { return 0 }
        return isSharedMajorCluster ? first.drawerStartY : first.startY
    }

    public var drawerSpanH: Double {
        guard let first = items.first, let last = items.last else { return 0 }
        if isSharedMajorCluster {
            let subSpan = (last.startY + last.spanH) - first.startY
            return max(first.drawerSpanH, subSpan)
        }
        return first.spanH
    }
}

public struct LiveRailSculptorStripView: View {
    public let edge: MountEdge
    public let store: PurahWorkspaceStore
    public let totalHeight: CGFloat

    @State private var hoveredStackTargetPodId: String? = nil
    @State private var draggingPodId: String? = nil
    @State private var draggingStackGroupId: String? = nil
    @State private var dragInitialCenterY: Double? = nil
    @State private var activeSnapGuideY: CGFloat? = nil
    @State private var lastSnapKind: SculptSnapKind = .free
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool { tokens.isDark }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }
    private var accentInk: Color { tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme) }
    private var controlRadius: CGFloat { CGFloat(tokens.geometry.controlRadius) }
    private var cardRadius: CGFloat { CGFloat(tokens.geometry.cardRadius) }

    public init(edge: MountEdge, store: PurahWorkspaceStore, totalHeight: CGFloat) {
        self.edge = edge
        self.store = store
        self.totalHeight = totalHeight
    }

    private func buildClusters(from layoutItems: [ResolvedPodLayoutItem]) -> [SculptRailCluster] {
        RailSpatialEngine.groupAdjacentClusters(from: layoutItems).map { cluster in
            SculptRailCluster(id: cluster.id, groupId: cluster.groupId, items: cluster.items)
        }
    }

    private struct RailOccupancy {
        let sumStandard: Double
        let netAvailable: Double
        let occupancyPercent: Int
        let isFull: Bool
    }

    private func computeOccupancy(
        clusters: [SculptRailCluster],
        safeHeight: Double,
        safeTop: Double,
        safeBottom: Double
    ) -> RailOccupancy {
        let availableH = max(safeBottom - safeTop, 160.0)
        let clusterGap = SculptMagneticSnapEngine.clusterGap
        let totalClusterGaps = Double(max(clusters.count - 1, 0)) * clusterGap
        let netAvailable = max(availableH - totalClusterGaps, Double(max(clusters.count, 1)) * 24.0)
        let subGap = 3.0

        var sumStandard = 0.0
        for cluster in clusters {
            if cluster.items.count == 1, let pod = cluster.items.first?.pod {
                let floor = store.standaloneMinimumRailHeight(for: pod.id)
                let maxVis = max(store.maxVisualHeight(for: pod.id, totalHeight: safeHeight), floor)
                sumStandard += min(max(pod.range.length * safeHeight, floor), maxVis)
            } else if cluster.items.count >= 2 {
                let totalSubGaps = Double(cluster.items.count - 1) * subGap
                let floor = max(96.0, Double(cluster.items.count) * 24.0)
                let sumSubLengths = cluster.items.reduce(0.0) { $0 + max($1.pod.range.length * safeHeight, 22.0) } + totalSubGaps
                sumStandard += max(sumSubLengths, floor)
            }
        }

        let isFull = !clusters.isEmpty && sumStandard >= (netAvailable - 0.5)
        let pct = clusters.isEmpty ? 0 : min(max(Int(((sumStandard / max(netAvailable, 1.0)) * 100.0).rounded()), 0), 100)
        return RailOccupancy(
            sumStandard: sumStandard,
            netAvailable: netAvailable,
            occupancyPercent: pct,
            isFull: isFull
        )
    }

    /// Inner 48% core stack detection: outer `max(26%, 16pt)` margins never
    /// accidentally trigger a Stack merge when dragging past or kissing a neighbor.
    private func detectStackTargetPodId(
        draggedItem: ResolvedPodLayoutItem,
        currentCenterY: Double,
        allItems: [ResolvedPodLayoutItem]
    ) -> String? {
        let draggedGroupId = draggedItem.majorGroupId
        for otherItem in allItems where otherItem.pod.id != draggedItem.pod.id {
            let otherGroupId = otherItem.majorGroupId
            if let g1 = draggedGroupId, let g2 = otherGroupId, g1 == g2 {
                continue
            }
            let rawTopY = otherItem.drawerStartY
            let rawSpan = otherItem.drawerSpanH
            let rawBottomY = rawTopY + rawSpan
            let inset = max(rawSpan * 0.26, 16.0)
            let topY = rawTopY + inset
            let bottomY = rawBottomY - inset
            if bottomY > topY && currentCenterY >= topY && currentCenterY <= bottomY {
                return otherItem.pod.id
            }
        }
        return nil
    }

    private func updateSnapFeedback(_ result: SculptMagneticSnapResult) {
        activeSnapGuideY = result.snapGuideY
        if result.kind != lastSnapKind {
            lastSnapKind = result.kind
            if result.kind != .free {
                store.triggerControlHaptic(.alignment)
            }
        }
    }

    private func clearSnapFeedback() {
        activeSnapGuideY = nil
        lastSnapKind = .free
    }

    private func handlePodDragChanged(
        item: ResolvedPodLayoutItem,
        translationY: CGFloat,
        allItems: [ResolvedPodLayoutItem],
        clusters: [SculptRailCluster],
        safeTop: Double,
        safeBottom: Double,
        isSubPodInCluster: Bool
    ) -> CGFloat {
        if draggingPodId != item.pod.id {
            draggingPodId = item.pod.id
            dragInitialCenterY = item.startY + (item.spanH * 0.5)
            clearSnapFeedback()
        }

        // Check if cursor crossed across the screen to the opposite rail
        let screenLoc = NSEvent.mouseLocation
        let screenFrame = SculptorScreenResolver.activeVisibleFrame()
        let isOnOppositeRail = (edge == .left && screenLoc.x >= screenFrame.maxX - RailSpatialEngine.sculptorStripWidth)
            || (edge == .right && screenLoc.x <= screenFrame.minX + RailSpatialEngine.sculptorStripWidth)
        if isOnOppositeRail {
            hoveredStackTargetPodId = nil
            clearSnapFeedback()
            store.updateExternalPodDrag(podId: item.pod.id, screenPoint: screenLoc, screenFrame: screenFrame)
            return translationY
        } else if store.externalDraggedPodId == item.pod.id {
            store.externalDraggedPodId = nil
            store.externalDragScreenLocation = nil
            store.externalDragTargetEdge = nil
            store.externalDragTargetPodId = nil
        }

        let baseCenter = dragInitialCenterY ?? (item.startY + item.spanH * 0.5)
        let currentCenterY = baseCenter + Double(translationY)
        let matchedTarget = detectStackTargetPodId(
            draggedItem: item,
            currentCenterY: currentCenterY,
            allItems: allItems
        )
        if matchedTarget != hoveredStackTargetPodId {
            hoveredStackTargetPodId = matchedTarget
            if matchedTarget != nil {
                store.triggerControlHaptic(.levelChange)
            }
        }

        guard !isSubPodInCluster else {
            clearSnapFeedback()
            return translationY
        }

        let otherClusters = clusters.filter { cl in !cl.items.contains(where: { $0.pod.id == item.pod.id }) }
        let proposedTopY = item.startY + Double(translationY)
        let snapResult = SculptMagneticSnapEngine.resolve(
            proposedTopY: proposedTopY,
            spanH: item.spanH,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: otherClusters,
            isStackHovering: matchedTarget != nil
        )
        updateSnapFeedback(snapResult)
        if matchedTarget != nil {
            return translationY
        }
        return CGFloat(snapResult.snappedTopY - item.startY)
    }

    private func reorderClusterIfCrossedMidpoints(
        draggedClusterId: String,
        anchorPodId: String,
        initialCenterY: Double,
        finalCenterY: Double,
        clusters: [SculptRailCluster]
    ) -> Bool {
        guard let myClusterIdx = clusters.firstIndex(where: { $0.id == draggedClusterId }) else {
            return false
        }
        if finalCenterY < initialCenterY - 12.0 {
            let aboveClusters = clusters[0..<myClusterIdx]
            if let firstCrossed = aboveClusters.first(where: { ($0.drawerStartY + $0.drawerSpanH * 0.5) > finalCenterY }),
               let targetPodId = firstCrossed.items.first?.pod.id {
                withAnimation(PurahMotionPolicy.surface) {
                    store.reorderCluster(
                        anchorPodId: anchorPodId,
                        beforeOrAfterTargetPodId: targetPodId,
                        placeAfter: false
                    )
                    store.triggerControlHaptic(.alignment)
                }
                return true
            }
        } else if finalCenterY > initialCenterY + 12.0 {
            let belowClusters = clusters[(myClusterIdx + 1)..<clusters.count]
            if let lastCrossed = belowClusters.last(where: { ($0.drawerStartY + $0.drawerSpanH * 0.5) < finalCenterY }),
               let targetPodId = lastCrossed.items.first?.pod.id {
                withAnimation(PurahMotionPolicy.surface) {
                    store.reorderCluster(
                        anchorPodId: anchorPodId,
                        beforeOrAfterTargetPodId: targetPodId,
                        placeAfter: true
                    )
                    store.triggerControlHaptic(.alignment)
                }
                return true
            }
        }
        return false
    }

    private func handlePodDragEnded(
        item: ResolvedPodLayoutItem,
        translationY: CGFloat,
        safeHeight: Double,
        safeTop: Double,
        safeBottom: Double,
        clusters: [SculptRailCluster],
        isCrowdedRail: Bool,
        isSubPodInCluster: Bool
    ) {
        let currentTargetId = hoveredStackTargetPodId
        let initialCenter = dragInitialCenterY ?? (item.startY + item.spanH * 0.5)

        hoveredStackTargetPodId = nil
        draggingPodId = nil
        dragInitialCenterY = nil
        clearSnapFeedback()

        // 1. Cross-rail drop onto opposite rail or opposite rail's stack
        if store.externalDraggedPodId == item.pod.id,
           let extEdge = store.externalDragTargetEdge,
           extEdge != edge {
            let screenFrame = SculptorScreenResolver.activeVisibleFrame()
            withAnimation(PurahMotionPolicy.drawerEntrance) {
                store.commitExternalPodDrag(podId: item.pod.id, screenFrame: screenFrame)
            }
            return
        }
        if store.externalDraggedPodId == item.pod.id {
            store.externalDraggedPodId = nil
            store.externalDragScreenLocation = nil
            store.externalDragTargetEdge = nil
            store.externalDragTargetPodId = nil
        }

        // 2. Release-to-Merge onto hovered target pod / Major Stack
        if let targetId = currentTargetId {
            withAnimation(PurahMotionPolicy.drawerEntrance) {
                store.addPodToMajorGroup(podId: item.pod.id, targetPodId: targetId)
                store.triggerControlHaptic(.levelChange)
            }
            return
        }

        // 3. Sub-pod internal reorder
        if isSubPodInCluster {
            if translationY < -14 && store.canMovePod(id: item.pod.id, direction: .up) {
                withAnimation(PurahMotionPolicy.surface) {
                    store.movePodInOrder(id: item.pod.id, direction: .up)
                    store.triggerControlHaptic(.alignment)
                }
            } else if translationY > 14 && store.canMovePod(id: item.pod.id, direction: .down) {
                withAnimation(PurahMotionPolicy.surface) {
                    store.movePodInOrder(id: item.pod.id, direction: .down)
                    store.triggerControlHaptic(.alignment)
                }
            }
            return
        }

        // 4. Standalone cluster drag -> reorder across neighbor clusters (including Major Stacks)
        let otherClusters = clusters.filter { cl in !cl.items.contains(where: { $0.pod.id == item.pod.id }) }
        let proposedTopY = item.startY + Double(translationY)
        let snapResult = SculptMagneticSnapEngine.resolve(
            proposedTopY: proposedTopY,
            spanH: item.spanH,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: otherClusters,
            isStackHovering: false
        )
        let finalCenterY = initialCenter + Double(translationY)
        let draggedClusterId = clusters.first(where: { cl in cl.items.contains(where: { $0.pod.id == item.pod.id }) })?.id ?? item.pod.id
        let didReorder = reorderClusterIfCrossedMidpoints(
            draggedClusterId: draggedClusterId,
            anchorPodId: item.pod.id,
            initialCenterY: initialCenter,
            finalCenterY: finalCenterY,
            clusters: clusters
        )

        // Never overwrite a crowded-rail swap with stale pre-swap ranges
        if didReorder && isCrowdedRail {
            return
        }

        let currentLength = store.pods.first(where: { $0.id == item.pod.id })?.range.length ?? item.pod.range.length
        let newStart = SculptMagneticSnapEngine.normalizedStart(
            for: snapResult,
            totalNormSpan: currentLength,
            safeHeight: safeHeight,
            safeTop: safeTop,
            safeBottom: safeBottom
        )
        withAnimation(PurahMotionPolicy.surface) {
            store.updatePodRange(
                id: item.pod.id,
                newRange: NormalizedRange(start: newStart, length: currentLength)
            )
        }
    }

    private func handleStackDragChanged(
        cluster: SculptRailCluster,
        groupId: String,
        translationY: CGFloat,
        clusters: [SculptRailCluster],
        safeTop: Double,
        safeBottom: Double
    ) -> CGFloat {
        if draggingStackGroupId != groupId {
            draggingStackGroupId = groupId
            clearSnapFeedback()
        }

        let otherClusters = clusters.filter { $0.id != cluster.id }
        let proposedTopY = cluster.drawerStartY + Double(translationY)
        let snapResult = SculptMagneticSnapEngine.resolve(
            proposedTopY: proposedTopY,
            spanH: cluster.drawerSpanH,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: otherClusters,
            isStackHovering: false
        )
        updateSnapFeedback(snapResult)
        return CGFloat(snapResult.snappedTopY - cluster.drawerStartY)
    }

    private func handleStackDragEnded(
        cluster: SculptRailCluster,
        groupId: String,
        translationY: CGFloat,
        clusters: [SculptRailCluster],
        safeHeight: Double,
        safeTop: Double,
        safeBottom: Double,
        isCrowdedRail: Bool
    ) {
        draggingStackGroupId = nil
        clearSnapFeedback()

        guard let anchorPodId = cluster.items.first?.pod.id else { return }
        let otherClusters = clusters.filter { $0.id != cluster.id }
        let proposedTopY = cluster.drawerStartY + Double(translationY)
        let snapResult = SculptMagneticSnapEngine.resolve(
            proposedTopY: proposedTopY,
            spanH: cluster.drawerSpanH,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: otherClusters,
            isStackHovering: false
        )

        let initialCenterY = cluster.drawerStartY + (cluster.drawerSpanH * 0.5)
        let finalCenterY = initialCenterY + Double(translationY)
        let didReorder = reorderClusterIfCrossedMidpoints(
            draggedClusterId: cluster.id,
            anchorPodId: anchorPodId,
            initialCenterY: initialCenterY,
            finalCenterY: finalCenterY,
            clusters: clusters
        )

        if didReorder && isCrowdedRail {
            return
        }

        let groupPods = store.pods.filter { $0.isEnabled && $0.edge == edge && $0.majorGroupId == groupId }
        let subGap = 0.004
        let stackTotalNormSpan = groupPods.reduce(0.0) { $0 + $1.range.length }
            + Double(max(groupPods.count - 1, 0)) * subGap
        let newStartRatio = SculptMagneticSnapEngine.normalizedStart(
            for: snapResult,
            totalNormSpan: stackTotalNormSpan,
            safeHeight: safeHeight,
            safeTop: safeTop,
            safeBottom: safeBottom
        )
        withAnimation(PurahMotionPolicy.surface) {
            store.moveMajorGroup(groupId: groupId, on: edge, newStartRatio: newStartRatio)
        }
    }

    public var body: some View {
        let safeHeight = max(Double(totalHeight), 400.0)
        let layoutItems = store.resolvedPhysicalLayout(for: edge, totalHeight: safeHeight)
        let clusters = buildClusters(from: layoutItems)
        let pages = store.paginatedPods(for: edge, totalHeight: safeHeight)
        let pageCount = max(pages.count, 1)
        let currentPage = min(max(store.currentRailPage(for: edge), 0), pageCount - 1)
        let isExternalDropEdge = (store.externalDragTargetEdge == edge)
        let safeTop = 72.0
        let safeBottom = pageCount > 1 ? (safeHeight - 48.0) : (safeHeight - 16.0)
        let occupancy = computeOccupancy(
            clusters: clusters,
            safeHeight: safeHeight,
            safeTop: safeTop,
            safeBottom: safeBottom
        )
        let isOnboardingPage = (store.isOnboardingGuideActive && store.onboardingStep == .coreGrammar && store.onboardingActiveGrammarSubstep == "pages")

        ZStack(alignment: .top) {
            // Theme-unified sculpting strip background
            let stripShape = PurahDrawerShape.edgeFlush(edge: edge, radius: CGFloat(tokens.geometry.drawerOuterRadius))
            Color.clear
                .frame(width: 210, height: totalHeight)
                .liquidDrawerBackground(shape: stripShape, accentColor: tokens.primaryAccent)
                .overlay(
                    stripShape
                        .strokeBorder(
                            isExternalDropEdge ? tokens.warningAccent : .clear,
                            lineWidth: isExternalDropEdge ? 2.2 : 0
                        )
                )

            // Subtle top & bottom track boundary hairline ticks
            railTrackBoundTicks(safeTop: safeTop, safeBottom: safeBottom)
                .zIndex(5)

            // Active magnetic snap laser guide
            if let snapY = activeSnapGuideY {
                Rectangle()
                    .fill(tokens.primaryAccent)
                    .frame(width: 196, height: 1.5)
                    .shadow(color: tokens.primaryAccent.opacity(0.75), radius: 4, x: 0, y: 0)
                    .offset(y: snapY - 0.75)
                    .allowsHitTesting(false)
                    .zIndex(350)
            }

            // Section A: Compact Multi-Page Deck Header (always <= 68pt bottom so safeTop = 72pt is collision-free)
            let deckHeaderH: CGFloat = isOnboardingPage ? 60 : 54
            pageDeckHeader(pages: pages, currentPage: currentPage, occupancy: occupancy)
                .frame(width: 200, height: deckHeaderH)
                .offset(y: 8)
                .zIndex(250)

            // Section B: 1:1 Physical Sculpting Capsules & Unified Shared Major Pod Outer Boxes
            if layoutItems.isEmpty {
                emptyRailPlaceholder
                    .frame(width: 196, height: 140)
                    .offset(y: max((totalHeight - 140) * 0.5, 80))
            } else {
                ForEach(clusters) { cluster in
                    if cluster.isSharedMajorCluster, let groupId = cluster.groupId {
                        let isClusterHighlighted = cluster.items.contains {
                            $0.pod.id == hoveredStackTargetPodId || $0.pod.id == store.externalDragTargetPodId
                        }
                        let isDraggingMember = cluster.items.contains { $0.pod.id == draggingPodId }
                        let isDraggingStack = (draggingStackGroupId == groupId)
                        LiveSculptMajorClusterBoxView(
                            cluster: cluster,
                            groupId: groupId,
                            edge: edge,
                            pageCount: pageCount,
                            totalHeight: totalHeight,
                            store: store,
                            isStackTargetHighlighted: isClusterHighlighted,
                            hasActiveStackMergeTarget: hoveredStackTargetPodId != nil || store.externalDraggedPodId != nil,
                            onCancelParentDragState: {
                                hoveredStackTargetPodId = nil
                                draggingPodId = nil
                                dragInitialCenterY = nil
                                clearSnapFeedback()
                            },
                            onSubPodDragChanged: { subItem, translationY in
                                _ = handlePodDragChanged(
                                    item: subItem,
                                    translationY: translationY,
                                    allItems: layoutItems,
                                    clusters: clusters,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom,
                                    isSubPodInCluster: true
                                )
                            },
                            onSubPodDragEnded: { subItem, translationY in
                                handlePodDragEnded(
                                    item: subItem,
                                    translationY: translationY,
                                    safeHeight: safeHeight,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom,
                                    clusters: clusters,
                                    isCrowdedRail: occupancy.isFull,
                                    isSubPodInCluster: true
                                )
                            },
                            onStackDragChanged: { draggedCluster, translationY in
                                handleStackDragChanged(
                                    cluster: draggedCluster,
                                    groupId: groupId,
                                    translationY: translationY,
                                    clusters: clusters,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom
                                )
                            },
                            onStackDragEnded: { draggedCluster, translationY in
                                handleStackDragEnded(
                                    cluster: draggedCluster,
                                    groupId: groupId,
                                    translationY: translationY,
                                    clusters: clusters,
                                    safeHeight: safeHeight,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom,
                                    isCrowdedRail: occupancy.isFull
                                )
                            }
                        )
                        .frame(width: 202, height: max(CGFloat(cluster.drawerSpanH), 84))
                        .offset(y: CGFloat(cluster.drawerStartY))
                        .zIndex(isDraggingStack ? 320 : (isDraggingMember ? 200 : (isClusterHighlighted ? 120 : 10)))
                    } else if let item = cluster.items.first {
                        let isHighlighted = (hoveredStackTargetPodId == item.pod.id || store.externalDragTargetPodId == item.pod.id)
                        let isDraggingThis = (draggingPodId == item.pod.id)
                        let isOnboardingStackDemo = (store.isOnboardingGuideActive && store.onboardingStep == .coreGrammar && store.onboardingActiveGrammarSubstep == "stack" && edge == .left)
                        let isStackIncomplete = !store.onboardingDidCreateStack
                        let stackRole: OnboardingStackRole = {
                            guard isOnboardingStackDemo && isStackIncomplete && clusters.count >= 2 else { return .none }
                            if cluster.id == clusters[0].id { return .target }
                            if cluster.id == clusters[1].id { return .source }
                            return .none
                        }()
                        LiveSculptPodCapsuleView(
                            item: item,
                            edge: edge,
                            pageCount: pageCount,
                            totalHeight: totalHeight,
                            store: store,
                            isStackTargetHighlighted: isHighlighted,
                            isDraggingThis: isDraggingThis,
                            onboardingStackRole: stackRole,
                            onDragMoveChanged: { translationY in
                                handlePodDragChanged(
                                    item: item,
                                    translationY: translationY,
                                    allItems: layoutItems,
                                    clusters: clusters,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom,
                                    isSubPodInCluster: false
                                )
                            },
                            onDragMoveEnded: { translationY in
                                handlePodDragEnded(
                                    item: item,
                                    translationY: translationY,
                                    safeHeight: safeHeight,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom,
                                    clusters: clusters,
                                    isCrowdedRail: occupancy.isFull,
                                    isSubPodInCluster: false
                                )
                            }
                        )
                        .frame(width: 198, height: max(CGFloat(item.spanH), 22))
                        .offset(y: CGFloat(item.startY))
                        .zIndex(isDraggingThis ? 200 : (isHighlighted ? 120 : 10))
                    }
                }
            }
        }
        .frame(width: 210, height: totalHeight, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .left ? .topLeading : .topTrailing)
        .fontDesign(tokens.fontDesign)
    }

    @ViewBuilder
    private func railTrackBoundTicks(safeTop: Double, safeBottom: Double) -> some View {
        ZStack(alignment: .top) {
            trackTickHairline
                .offset(y: CGFloat(safeTop))
            trackTickHairline
                .offset(y: CGFloat(safeBottom))
        }
        .frame(width: 196, height: totalHeight, alignment: .top)
        .allowsHitTesting(false)
    }

    private var trackTickHairline: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(tokens.hairlineBorder.opacity(0.7))
                .frame(width: 5, height: 1)
            Rectangle()
                .fill(tokens.hairlineBorder.opacity(0.32))
                .frame(height: 0.75)
            Rectangle()
                .fill(tokens.hairlineBorder.opacity(0.7))
                .frame(width: 5, height: 1)
        }
        .frame(width: 196, height: 1)
    }

    @ViewBuilder
    private func pageDeckHeader(pages: [[SlotPod]], currentPage: Int, occupancy: RailOccupancy) -> some View {
        let totalPages = max(pages.count, 1)
        let canSplitNewPage = currentPage < pages.count && pages[currentPage].count > 1
        let isOnboardingPage = (store.isOnboardingGuideActive && store.onboardingStep == .coreGrammar && store.onboardingActiveGrammarSubstep == "pages")

        VStack(alignment: .leading, spacing: isOnboardingPage ? 2 : 4) {
            HStack(spacing: 4) {
                Text(String(format: "sculptor.pagedSpaces".localized, pages.count))
                    .font(tokens.displayFont(size: 9.5, weight: .bold))
                    .foregroundColor(accentInk)
                    .lineLimit(1)

                Spacer(minLength: 2)

                // Rail occupancy badge (% or FULL)
                Text(occupancy.isFull ? "sculptor.capacity.full".localized : "\(occupancy.occupancyPercent)%")
                    .font(tokens.monoFont(size: 8, weight: .bold))
                    .foregroundColor(
                        occupancy.isFull
                            ? tokens.warningAccent.contrastingSolidInk
                            : tokens.hudSecondaryInk
                    )
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(occupancy.isFull ? tokens.warningAccent : tokens.controlFill)
                    )
                    .help("help.sculptorCapacity".localized)
                    .accessibilityLabel("help.sculptorCapacity".localized)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(0..<totalPages, id: \.self) { pIdx in
                        let isSelected = (pIdx == currentPage)
                        let pagePods = pIdx < pages.count ? pages[pIdx] : []
                        let isPagePillHighlighted = isOnboardingPage && store.onboardingDidCreatePage && !store.onboardingDidSwitchPage
                        Button {
                            withAnimation(PurahMotionPolicy.surface) {
                                store.setRailPage(pIdx, for: edge)
                                store.triggerControlHaptic(.alignment)
                            }
                        } label: {
                            HStack(spacing: 3.5) {
                                Text("P\(pIdx + 1) (\(pagePods.count))")
                                    .font(tokens.monoFont(size: 9, weight: .bold))
                                    .foregroundColor(isSelected ? tokens.primaryAccent.contrastingSolidInk : tokens.hudPrimaryInk)

                                HStack(spacing: 2) {
                                    ForEach(pagePods.prefix(4)) { p in
                                        Circle()
                                            .fill(isSelected ? tokens.primaryAccent.contrastingSolidInk.opacity(0.75) : palette.podInkColor(for: p.id, store: store, colorScheme: tokens.colorScheme))
                                            .frame(width: 4, height: 4)
                                    }
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, isOnboardingPage ? 2.5 : 3.5)
                            .background(
                                Capsule()
                                    .fill(isSelected ? tokens.primaryAccent : (isPagePillHighlighted ? tokens.warningAccent.opacity(0.3) : tokens.controlFill))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(
                                        isPagePillHighlighted ? tokens.warningAccent : tokens.primaryAccent.opacity(isSelected ? 1.0 : 0.35),
                                        lineWidth: isPagePillHighlighted ? 1.8 : 0.8
                                    )
                            )
                        }
                        .buttonStyle(.tactile)
                        .help(String(format: "sculptor.pageNumber".localized, pIdx + 1))
                        .accessibilityLabel(String(format: "sculptor.pageNumber".localized, pIdx + 1))
                    }

                    let isCreatePageHighlighted = isOnboardingPage && !store.onboardingDidCreatePage
                    Button {
                        guard currentPage < pages.count,
                              pages[currentPage].count > 1,
                              let lastPod = pages[currentPage].last else { return }
                        withAnimation(PurahMotionPolicy.surface) {
                            store.setPodPage(id: lastPod.id, pageIndex: pages.count)
                            store.triggerControlHaptic(.alignment)
                        }
                    } label: {
                        Text("sculptor.addPage".localized)
                            .font(tokens.bodyFont(size: 8.5, weight: .bold))
                            .foregroundColor(
                                (canSplitNewPage || isCreatePageHighlighted)
                                    ? (isCreatePageHighlighted ? tokens.warningAccent.contrastingSolidInk : accentInk)
                                    : tokens.hudSecondaryInk
                            )
                            .padding(.horizontal, 6)
                            .padding(.vertical, isOnboardingPage ? 2.5 : 3.5)
                            .background(
                                Capsule()
                                    .fill(isCreatePageHighlighted ? tokens.warningAccent : tokens.primaryAccent.opacity(canSplitNewPage ? 0.16 : 0.06))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(isCreatePageHighlighted ? tokens.warningAccent : tokens.primaryAccent.opacity(canSplitNewPage ? 0.55 : 0.2), lineWidth: isCreatePageHighlighted ? 1.8 : 0.8)
                            )
                    }
                    .buttonStyle(.tactile)
                    .opacity((canSplitNewPage || isCreatePageHighlighted) ? 1.0 : 0.45)
                    .disabled(!canSplitNewPage && !isCreatePageHighlighted)
                    .help("help.moveBottomToNewPage".localized)
                    .accessibilityLabel("help.moveBottomToNewPage".localized)
                }
            }

            if isOnboardingPage {
                if !store.onboardingDidCreatePage {
                    Text("onboarding.step4.createPageHint".localized)
                        .font(tokens.bodyFont(size: 7.5, weight: .bold))
                        .foregroundColor(tokens.warningAccent.contrastingSolidInk)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.warningAccent))
                } else if !store.onboardingDidSwitchPage {
                    Text("onboarding.step4.switchPageHint".localized)
                        .font(tokens.bodyFont(size: 7.5, weight: .bold))
                        .foregroundColor(tokens.primaryAccent.contrastingSolidInk)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.primaryAccent))
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isOnboardingPage ? 3 : 5)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(tokens.hudStrongFill)
                .overlay(
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .stroke(isDark ? tokens.primaryAccent.opacity(0.65) : tokens.cardBorder, lineWidth: 1.0)
                )
        )
    }

    private var emptyRailPlaceholder: some View {
        let isOnboardingMount = store.isOnboardingGuideActive && store.onboardingStep == .pickOrCustomRig
        return VStack(spacing: 8) {
            Image(systemName: isOnboardingMount ? "target" : "plus.rectangle.on.folder")
                .font(.system(size: isOnboardingMount ? 24 : 20, weight: .semibold))
                .foregroundColor(accentInk)

            if isOnboardingMount {
                Text("onboarding.step1.railHint".localized)
                    .font(tokens.displayFont(size: 10.5, weight: .bold))
                    .foregroundColor(accentInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tokens.primaryAccent.opacity(0.18))
                    .clipShape(Capsule())
            } else {
                Text(String(format: "sculptor.emptyRail".localized, SculptorPodContextMenu.railDirectionName(for: edge)))
                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(isOnboardingMount ? tokens.primaryAccent.opacity(0.12) : tokens.cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: isOnboardingMount ? 2.0 : 1.2, dash: isOnboardingMount ? [6, 3] : [5, 4]))
                        .foregroundColor(tokens.primaryAccent.opacity(isOnboardingMount ? 0.95 : 0.45))
                )
        )
    }
}

public struct LiveSculptMajorClusterBoxView: View {
    public let cluster: SculptRailCluster
    public let groupId: String
    public let edge: MountEdge
    public let pageCount: Int
    public let totalHeight: CGFloat
    public let store: PurahWorkspaceStore
    public let isStackTargetHighlighted: Bool
    public let hasActiveStackMergeTarget: Bool
    public let onCancelParentDragState: () -> Void
    public let onSubPodDragChanged: (ResolvedPodLayoutItem, CGFloat) -> Void
    public let onSubPodDragEnded: (ResolvedPodLayoutItem, CGFloat) -> Void
    public let onStackDragChanged: (SculptRailCluster, CGFloat) -> CGFloat
    public let onStackDragEnded: (SculptRailCluster, CGFloat) -> Void

    @State private var resizeInitialVisualSpan: Double? = nil
    @State private var lastResizeHapticStep: Int = 0
    @State private var isResizeHovered: Bool = false
    @State private var activeDraggingSubId: String? = nil
    @State private var activeSubDragOffset: CGSize = .zero
    @State private var isSubPodPulledOutside: Bool = false
    @State private var detachHoverTask: Task<Void, Never>? = nil
    @State private var didAutoDetachDuringDrag: Bool = false
    @State private var stackDragOffsetY: CGFloat = 0
    @State private var isDraggingStackHeader: Bool = false
    @State private var isStackHeaderHovered: Bool = false
    @State private var hoveredSubBodyId: String? = nil
    @State private var activeResizingSubId: String? = nil
    @State private var subResizeInitialLength: Double? = nil
    @State private var lastSubResizeHapticStep: Int = 0
    @State private var hoveredSubResizeId: String? = nil
    @State private var isPulseOn: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool { tokens.isDark }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }
    private var controlRadius: CGFloat { CGFloat(tokens.geometry.controlRadius) }
    private var cardRadius: CGFloat { CGFloat(tokens.geometry.cardRadius) }
    private var warningInk: Color { tokens.warningAccent.adaptiveInk(for: tokens.colorScheme) }

    public init(
        cluster: SculptRailCluster,
        groupId: String,
        edge: MountEdge,
        pageCount: Int = 1,
        totalHeight: CGFloat,
        store: PurahWorkspaceStore,
        isStackTargetHighlighted: Bool = false,
        hasActiveStackMergeTarget: Bool = false,
        onCancelParentDragState: @escaping () -> Void = {},
        onSubPodDragChanged: @escaping (ResolvedPodLayoutItem, CGFloat) -> Void = { _, _ in },
        onSubPodDragEnded: @escaping (ResolvedPodLayoutItem, CGFloat) -> Void = { _, _ in },
        onStackDragChanged: @escaping (SculptRailCluster, CGFloat) -> CGFloat = { _, translationY in translationY },
        onStackDragEnded: @escaping (SculptRailCluster, CGFloat) -> Void = { _, _ in }
    ) {
        self.cluster = cluster
        self.groupId = groupId
        self.edge = edge
        self.pageCount = pageCount
        self.totalHeight = totalHeight
        self.store = store
        self.isStackTargetHighlighted = isStackTargetHighlighted
        self.hasActiveStackMergeTarget = hasActiveStackMergeTarget
        self.onCancelParentDragState = onCancelParentDragState
        self.onSubPodDragChanged = onSubPodDragChanged
        self.onSubPodDragEnded = onSubPodDragEnded
        self.onStackDragChanged = onStackDragChanged
        self.onStackDragEnded = onStackDragEnded
    }

    private func computeDetachTargetY(
        subItem: ResolvedPodLayoutItem,
        translation: CGSize,
        safeTotalH: Double
    ) -> Double {
        let currentSubCenterY = subItem.startY + (subItem.spanH * 0.5) + Double(translation.height)
        let isPulledVerticallyOut = (currentSubCenterY < cluster.drawerStartY - 14.0)
            || (currentSubCenterY > cluster.drawerStartY + cluster.drawerSpanH + 14.0)
        if isPulledVerticallyOut {
            return currentSubCenterY
        }
        let placeBelow = cluster.drawerStartY + cluster.drawerSpanH + 40.0 + (subItem.spanH * 0.5)
        if placeBelow + (subItem.spanH * 0.5) < safeTotalH - 20.0 {
            return placeBelow
        }
        return max(cluster.drawerStartY - 40.0 - (subItem.spanH * 0.5), 40.0)
    }

    /// Layout metrics derived once per body evaluation.
    ///
    /// They live in a value type rather than a fistful of `let`s inside `body`
    /// so each sub-view below can take one parameter instead of eight. Splitting
    /// the hierarchy is also what keeps every view builder small enough for the
    /// type checker: the single 490-line body timed out under Swift 6.2.4 even
    /// though the same code compiled under 6.4.
    private struct ClusterMetrics {
        let safeTotalH: Double
        let boxH: CGFloat
        let headerH: CGFloat
        let gripH: CGFloat
        let innerSpacing: CGFloat
        let count: Int
        let totalSubSpan: Double
        let netSliceBudget: CGFloat
    }

    private var metrics: ClusterMetrics {
        let boxH = max(CGFloat(cluster.drawerSpanH), 84.0)
        let headerH: CGFloat = 22.0
        let gripH: CGFloat = 12.0
        let innerSpacing: CGFloat = 3.0
        let count = max(cluster.items.count, 1)
        let innerAvailableH = max(boxH - headerH - gripH - 6.0, CGFloat(count) * 20.0)
        let totalSubSpan = max(cluster.items.reduce(0.0) { $0 + max($1.spanH, 18.0) }, 1.0)
        let totalInnerGaps = CGFloat(max(count - 1, 0)) * innerSpacing
        let netSliceBudget = max(innerAvailableH - totalInnerGaps, CGFloat(count) * 18.0)

        return ClusterMetrics(
            safeTotalH: max(Double(totalHeight), 400.0),
            boxH: boxH,
            headerH: headerH,
            gripH: gripH,
            innerSpacing: innerSpacing,
            count: count,
            totalSubSpan: totalSubSpan,
            netSliceBudget: netSliceBudget
        )
    }

    public var body: some View {
        let m = metrics

        ZStack {
            clusterBox(m)

            if isStackTargetHighlighted {
                Text("sculptor.stackHint".localized)
                    .font(tokens.displayFont(size: 9.5, weight: .bold))
                    .foregroundColor(tokens.warningAccent.contrastingSolidInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(tokens.warningAccent))
                    .shadow(color: tokens.contactShadow, radius: 5)
            }
        }
        .scaleEffect(isDraggingStackHeader ? 1.02 : 1.0)
        .offset(y: isDraggingStackHeader ? stackDragOffsetY : 0)
        .fontDesign(tokens.fontDesign)
        .onChange(of: isStackTargetHighlighted) { _, highlighted in
            guard PurahMotionPolicy.allowsAmbientAnimation(reduceMotion: reduceMotion) else {
                isPulseOn = highlighted
                return
            }
            if highlighted {
                withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) {
                    isPulseOn = true
                }
            } else {
                isPulseOn = false
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
    }

    private func clusterBox(_ m: ClusterMetrics) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            stackHeader(m)

            if store.isOnboardingGuideActive && store.onboardingStep == .coreGrammar && store.onboardingActiveGrammarSubstep == "stack" && store.onboardingDidCreateStack {
                HStack(spacing: 3) {
                    Text("onboarding.step3.successBadge".localized)
                        .font(tokens.displayFont(size: 8, weight: .bold))
                        .foregroundColor(tokens.successAccent.contrastingSolidInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(tokens.successAccent))
                }
                .padding(.horizontal, 7)
                .padding(.top, 2)
            }

            subPodSlices(m)

            Spacer(minLength: 0)

            bottomResizeGrip(m)
        }
        .frame(width: 202, height: m.boxH, alignment: .topLeading)
        .liquidCardBackground(cornerRadius: cardRadius, strokeColor: tokens.warningAccent)
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(
                    tokens.warningAccent.opacity(isStackTargetHighlighted ? (isPulseOn ? 1.0 : 0.65) : 0.92),
                    lineWidth: isStackTargetHighlighted ? (isPulseOn ? 3.2 : 2.4) : 1.8
                )
        )
        .shadow(
            color: isStackTargetHighlighted ? tokens.warningAccent.opacity(isPulseOn ? 0.85 : 0.45) : tokens.warningAccent.opacity(0.22),
            radius: isStackTargetHighlighted ? 11 : 4
        )
    }

    /// Top header bar: shared stack summary (draggable vertically at 60-120fps) + [Unstack All].
    private func stackHeader(_ m: ClusterMetrics) -> some View {
        HStack(spacing: 4) {
            Text(String(format: "sculptor.stackSummary".localized, cluster.pods.count, Int(cluster.drawerSpanH)))
                .font(tokens.displayFont(size: 9, weight: .bold))
                .foregroundColor(warningInk)
                .lineLimit(1)

            Spacer(minLength: 2)

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.unstackMajorGroup(groupId: groupId, on: edge)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("sculptor.unstackAll".localized)
                    .font(tokens.bodyFont(size: 8, weight: .bold))
                    .foregroundColor(warningInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.warningAccent.opacity(0.20))
                    )
            }
            .buttonStyle(.tactile)
            .help("help.unstackAllPods".localized)
            .accessibilityLabel("help.unstackAllPods".localized)
        }
        .padding(.horizontal, 7)
        .frame(height: m.headerH)
        .background(tokens.warningAccent.opacity(0.14))
        .contentShape(Rectangle())
        .onHover { hovering in
            isStackHeaderHovered = hovering
            if hovering {
                (isDraggingStackHeader ? NSCursor.closedHand : NSCursor.openHand).set()
            } else if !isDraggingStackHeader {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { value in
                    if !isDraggingStackHeader {
                        isDraggingStackHeader = true
                        NSCursor.closedHand.set()
                    }
                    stackDragOffsetY = onStackDragChanged(cluster, value.translation.height)
                }
                .onEnded { value in
                    isDraggingStackHeader = false
                    stackDragOffsetY = 0
                    (isStackHeaderHovered ? NSCursor.openHand : NSCursor.arrow).set()
                    onStackDragEnded(cluster, value.translation.height)
                }
        )
        .help("help.dragMoveStack".localized)
        .accessibilityLabel("help.dragMoveStack".localized)
    }

    private func subPodSlices(_ m: ClusterMetrics) -> some View {
        VStack(spacing: m.innerSpacing) {
            ForEach(cluster.items) { subItem in
                subPodSlice(subItem, m: m)
            }
        }
        .padding(.horizontal, 5)
    }

    private func subPodSlice(_ subItem: ResolvedPodLayoutItem, m: ClusterMetrics) -> some View {
        let pod = subItem.pod
        let podColor = palette.podInkColor(for: pod.id, store: store, colorScheme: tokens.colorScheme)
        let sliceRatio = CGFloat(max(subItem.spanH, 18.0) / m.totalSubSpan)
        let sliceH = max(m.netSliceBudget * sliceRatio, 20.0)
        let isDraggingSub = (activeDraggingSubId == pod.id)
        let isSubResizeHovered = (hoveredSubResizeId == pod.id)

        return ZStack {
            VStack(alignment: .leading, spacing: 0) {
                subPodBody(subItem, pod: pod, podColor: podColor, sliceH: sliceH, m: m)

                // Sub-Pod Resize Handle (`── ══ ──`, 11pt hit target)
                subResizeHandle(pod: pod, podColor: podColor, isSubResizeHovered: isSubResizeHovered, m: m)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(height: sliceH, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(podColor.opacity(isDraggingSub && isSubPodPulledOutside ? 0.36 : (isDark ? 0.18 : 0.13)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(
                        isDraggingSub && isSubPodPulledOutside ? tokens.primaryAccent : podColor.opacity(0.55),
                        lineWidth: isDraggingSub && isSubPodPulledOutside ? 1.8 : 0.9
                    )
            )
            .purahContextMenu(store: store) {
                SculptorPodContextMenu.entries(
                    for: pod,
                    edge: edge,
                    pageCount: pageCount,
                    isStacked: true,
                    store: store
                )
            }

            if isDraggingSub && isSubPodPulledOutside {
                Text("sculptor.detachHint".localized)
                    .font(tokens.displayFont(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.primaryAccent.contrastingSolidInk)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(tokens.primaryAccent))
                    .shadow(color: tokens.contactShadow, radius: 4)
            }
        }
        .scaleEffect(isDraggingSub ? (isSubPodPulledOutside ? 1.05 : 1.02) : 1.0)
        .offset(
            x: isDraggingSub ? activeSubDragOffset.width : 0,
            y: isDraggingSub ? activeSubDragOffset.height : 0
        )
        .zIndex(isDraggingSub ? 50 : 1)
    }

    /// Upper draggable area of one sub-pod slice: header row, optional action
    /// toolbar, and the drag-to-detach gesture.
    private func subPodBody(
        _ subItem: ResolvedPodLayoutItem,
        pod: SlotPod,
        podColor: Color,
        sliceH: CGFloat,
        m: ClusterMetrics
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            subPodHeaderRow(subItem, pod: pod, podColor: podColor)

            // Row 2: Action Toolbar Row — shown when sliceH >= 48
            if sliceH >= 48 {
                subPodToolbar(pod: pod)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, sliceH >= 48 ? 5 : 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredSubBodyId = pod.id
                (activeDraggingSubId == pod.id ? NSCursor.closedHand : NSCursor.openHand).set()
            } else if hoveredSubBodyId == pod.id {
                hoveredSubBodyId = nil
                if activeDraggingSubId != pod.id {
                    NSCursor.arrow.set()
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in
                    if activeDraggingSubId != pod.id {
                        activeDraggingSubId = pod.id
                        didAutoDetachDuringDrag = false
                        isSubPodPulledOutside = false
                        NSCursor.closedHand.set()
                    }
                    guard !didAutoDetachDuringDrag else { return }

                    activeSubDragOffset = value.translation
                    onSubPodDragChanged(subItem, value.translation.height)

                    let currentSubCenterY = subItem.startY + (subItem.spanH * 0.5) + Double(value.translation.height)
                    let isPulledVerticallyOut = (currentSubCenterY < cluster.drawerStartY - 14.0)
                        || (currentSubCenterY > cluster.drawerStartY + cluster.drawerSpanH + 14.0)
                    let isPulledHorizontallyOut = abs(value.translation.width) > 36.0
                    let pulledOut = isPulledVerticallyOut || isPulledHorizontallyOut

                    if pulledOut && !isSubPodPulledOutside {
                        isSubPodPulledOutside = true
                        store.triggerControlHaptic(.alignment)
                        detachHoverTask?.cancel()
                        detachHoverTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            guard !Task.isCancelled else { return }
                            guard activeDraggingSubId == pod.id,
                                  isSubPodPulledOutside,
                                  !didAutoDetachDuringDrag,
                                  !hasActiveStackMergeTarget else { return }
                            let latestOffset = activeSubDragOffset
                            let targetY = computeDetachTargetY(
                                subItem: subItem,
                                translation: latestOffset,
                                safeTotalH: m.safeTotalH
                            )
                            didAutoDetachDuringDrag = true
                            isSubPodPulledOutside = false
                            activeDraggingSubId = nil
                            activeSubDragOffset = .zero
                            NSCursor.arrow.set()
                            onCancelParentDragState()
                            withAnimation(PurahMotionPolicy.chipLift) {
                                store.detachPodFromMajorGroup(
                                    id: pod.id,
                                    targetCenterY: targetY,
                                    totalHeight: m.safeTotalH
                                )
                                store.triggerControlHaptic(.levelChange)
                            }
                        }
                    } else if !pulledOut && isSubPodPulledOutside {
                        detachHoverTask?.cancel()
                        detachHoverTask = nil
                        isSubPodPulledOutside = false
                    }
                }
                .onEnded { value in
                    detachHoverTask?.cancel()
                    detachHoverTask = nil

                    let wasAutoDetached = didAutoDetachDuringDrag
                    let wasPulledOut = isSubPodPulledOutside

                    activeDraggingSubId = nil
                    activeSubDragOffset = .zero
                    isSubPodPulledOutside = false
                    didAutoDetachDuringDrag = false
                    (hoveredSubBodyId == pod.id ? NSCursor.openHand : NSCursor.arrow).set()

                    guard !wasAutoDetached else { return }

                    let currentSubCenterY = subItem.startY + (subItem.spanH * 0.5) + Double(value.translation.height)
                    let isPulledVerticallyOut = (currentSubCenterY < cluster.drawerStartY - 14.0)
                        || (currentSubCenterY > cluster.drawerStartY + cluster.drawerSpanH + 14.0)
                    let isPulledHorizontallyOut = abs(value.translation.width) > 36.0
                    let pulledOut = wasPulledOut || isPulledVerticallyOut || isPulledHorizontallyOut

                    if pulledOut && !hasActiveStackMergeTarget {
                        let targetY = computeDetachTargetY(
                            subItem: subItem,
                            translation: value.translation,
                            safeTotalH: m.safeTotalH
                        )
                        onCancelParentDragState()
                        withAnimation(PurahMotionPolicy.chipLift) {
                            store.detachPodFromMajorGroup(
                                id: pod.id,
                                targetCenterY: targetY,
                                totalHeight: m.safeTotalH
                            )
                            store.triggerControlHaptic(.levelChange)
                        }
                    } else {
                        onSubPodDragEnded(subItem, value.translation.height)
                    }
                }
        )
    }

    /// Row 1 of a slice: plugin name and its unmount button.
    private func subPodHeaderRow(
        _ subItem: ResolvedPodLayoutItem,
        pod: SlotPod,
        podColor: Color
    ) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(podColor)
                .frame(width: 3, height: 12)

            Image(systemName: pod.systemIcon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(podColor)

            Text(pod.name)
                .font(tokens.displayFont(size: 11, weight: .bold))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)

            Spacer(minLength: 2)

            Text(String(format: "sculptor.spanHeight".localized, Int(subItem.spanH)))
                .font(tokens.monoFont(size: 8.5, weight: .semibold))
                .foregroundColor(podColor)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(podColor.opacity(0.18)))

            // Unmount button [✕]
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.unmountPod(id: pod.id)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(tokens.dangerAccent.opacity(0.9))
            }
            .buttonStyle(.tactile)
            .help(String(format: "help.unmountFromRail".localized, pod.name))
            .accessibilityLabel(String(format: "help.unmountFromRail".localized, pod.name))
        }
    }

    /// Row 2 of a slice: reorder / split / throw-to-other-rail controls.
    private func subPodToolbar(pod: SlotPod) -> some View {
        let oppositeEdge: MountEdge = edge == .left ? .right : .left
        let moveOtherLabel = String(
            format: "help.moveOtherRail".localized,
            pod.name,
            SculptorPodContextMenu.railDirectionName(for: oppositeEdge)
        )

        let canMoveUp = store.canMovePod(id: pod.id, direction: .up)
        let canMoveDown = store.canMovePod(id: pod.id, direction: .down)

        return HStack(spacing: 4) {
            // Move Up [↑]
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.movePodInOrder(id: pod.id, direction: .up)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("↑")
                    .font(tokens.monoFont(size: 9, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .frame(width: 18, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlElevatedFill)
                    )
                    .opacity(canMoveUp ? 1.0 : 0.35)
            }
            .buttonStyle(.tactile)
            .disabled(!canMoveUp)
            .help("help.moveUpInStack".localized)
            .accessibilityLabel("help.moveUpInStack".localized)

            // Move Down [↓]
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.movePodInOrder(id: pod.id, direction: .down)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("↓")
                    .font(tokens.monoFont(size: 9, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .frame(width: 18, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlElevatedFill)
                    )
                    .opacity(canMoveDown ? 1.0 : 0.35)
            }
            .buttonStyle(.tactile)
            .disabled(!canMoveDown)
            .help("help.moveDownInStack".localized)
            .accessibilityLabel("help.moveDownInStack".localized)

            // Pop Out / Split from Stack [Split]
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.splitPodFromMajorGroup(id: pod.id)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "scissors")
                        .font(.system(size: 8, weight: .bold))
                    Text("sculptor.split".localized)
                        .font(tokens.bodyFont(size: 8, weight: .bold))
                }
                .foregroundColor(warningInk)
                .padding(.horizontal, 5)
                .frame(height: 17)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.warningAccent.opacity(0.22))
                )
            }
            .buttonStyle(.tactile)
            .help(String(format: "help.popOutOfStack".localized, pod.name))
            .accessibilityLabel(String(format: "help.popOutOfStack".localized, pod.name))

            Spacer(minLength: 0)

            // Throw to Opposite Rail [⇄]
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.splitPodFromMajorGroup(id: pod.id)
                    store.movePod(id: pod.id, to: oppositeEdge)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("⇄")
                    .font(tokens.bodyFont(size: 9, weight: .bold))
                    .foregroundColor(warningInk)
                    .frame(width: 19, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.warningAccent.opacity(0.18))
                    )
            }
            .buttonStyle(.tactile)
            .help(moveOtherLabel)
            .accessibilityLabel(moveOtherLabel)
        }
    }

    private func subResizeHandle(
        pod: SlotPod,
        podColor: Color,
        isSubResizeHovered: Bool,
        m: ClusterMetrics
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(height: 11)

            Capsule()
                .fill(isSubResizeHovered ? tokens.hudPrimaryInk : podColor.opacity(0.80))
                .frame(width: isSubResizeHovered ? 38 : 26, height: 3)
                .animation(PurahMotionPolicy.micro, value: isSubResizeHovered)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 11)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredSubResizeId = pod.id
                NSCursor.resizeUpDown.set()
            } else if hoveredSubResizeId == pod.id {
                hoveredSubResizeId = nil
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if subResizeInitialLength == nil || activeResizingSubId != pod.id {
                        activeResizingSubId = pod.id
                        subResizeInitialLength = max(pod.range.length, 0.03)
                        lastSubResizeHapticStep = 0
                    }
                    let deltaY = Double(value.translation.height)
                    let step = Int(deltaY / 16.0)
                    if step != lastSubResizeHapticStep {
                        lastSubResizeHapticStep = step
                        store.triggerControlHaptic(.alignment)
                    }
                    let baseLen = subResizeInitialLength ?? max(pod.range.length, 0.03)
                    let clusterTotalRatio = max(cluster.items.reduce(0.0) { $0 + max($1.pod.range.length, 0.025) }, 0.05)
                    let clusterRenderedSubRatio = max(cluster.items.reduce(0.0) { $0 + $1.spanH } / m.safeTotalH, 0.05)
                    let ratioPerScreenUnit = clusterTotalRatio / clusterRenderedSubRatio
                    let targetRatio = max(baseLen + (deltaY / m.safeTotalH) * ratioPerScreenUnit, 0.03)
                    store.resizeSubPodInMajorGroup(
                        podId: pod.id,
                        on: edge,
                        newSubSpanRatio: targetRatio
                    )
                }
                .onEnded { _ in
                    activeResizingSubId = nil
                    subResizeInitialLength = nil
                    lastSubResizeHapticStep = 0
                }
        )
        .help(String(format: "help.dragResizeInStack".localized, pod.name))
        .accessibilityLabel(String(format: "help.dragResizeInStack".localized, pod.name))
    }

    /// Unified bottom resize grip bar wired to `sculptResizeCluster`.
    private func bottomResizeGrip(_ m: ClusterMetrics) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(height: m.gripH)

            Capsule()
                .fill(isResizeHovered ? tokens.hudPrimaryInk : warningInk.opacity(0.85))
                .frame(width: isResizeHovered ? 46 : 32, height: 3.5)
                .animation(PurahMotionPolicy.micro, value: isResizeHovered)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isResizeHovered = hovering
            if hovering {
                NSCursor.resizeUpDown.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    guard let anchorPodId = cluster.items.first?.pod.id else { return }
                    if resizeInitialVisualSpan == nil {
                        resizeInitialVisualSpan = cluster.drawerSpanH
                        lastResizeHapticStep = 0
                    }
                    let deltaY = Double(value.translation.height)
                    let step = Int(deltaY / 20.0)
                    if step != lastResizeHapticStep {
                        lastResizeHapticStep = step
                        store.triggerControlHaptic(.alignment)
                    }
                    let baseSpan = resizeInitialVisualSpan ?? cluster.drawerSpanH
                    store.sculptResizeCluster(
                        anchorPodId: anchorPodId,
                        desiredVisualSpan: baseSpan + deltaY,
                        totalHeight: m.safeTotalH
                    )
                }
                .onEnded { _ in
                    resizeInitialVisualSpan = nil
                    lastResizeHapticStep = 0
                }
        )
        .help("help.dragResizeMajor".localized)
        .accessibilityLabel("help.dragResizeMajor".localized)
    }
}

public struct LiveSculptPodCapsuleView: View {
    public let item: ResolvedPodLayoutItem
    public let edge: MountEdge
    public let pageCount: Int
    public let totalHeight: CGFloat
    public let store: PurahWorkspaceStore
    public let isStackTargetHighlighted: Bool
    public let isDraggingThis: Bool
    public let onboardingStackRole: OnboardingStackRole
    public let onDragMoveChanged: (CGFloat) -> CGFloat
    public let onDragMoveEnded: (CGFloat) -> Void

    @State private var isMovingPod: Bool = false
    @State private var isBodyHovered: Bool = false
    @State private var dragVisualOffsetY: CGFloat = 0.0
    @State private var resizeInitialVisualSpan: Double? = nil
    @State private var lastResizeHapticStep: Int = 0
    @State private var isResizeHovered: Bool = false
    @State private var isPulseOn: Bool = false
    @State private var arrowBounce: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var pod: SlotPod {
        item.pod
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool { tokens.isDark }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }
    private var accentInk: Color { tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme) }
    private var warningInk: Color { tokens.warningAccent.adaptiveInk(for: tokens.colorScheme) }
    private var controlRadius: CGFloat { CGFloat(tokens.geometry.controlRadius) }
    private var cardRadius: CGFloat { CGFloat(tokens.geometry.cardRadius) }

    private var podColor: Color {
        palette.podInkColor(for: pod.id, store: store, colorScheme: tokens.colorScheme)
    }

    public init(
        item: ResolvedPodLayoutItem,
        edge: MountEdge,
        pageCount: Int,
        totalHeight: CGFloat,
        store: PurahWorkspaceStore,
        isStackTargetHighlighted: Bool = false,
        isDraggingThis: Bool = false,
        onboardingStackRole: OnboardingStackRole = .none,
        onDragMoveChanged: @escaping (CGFloat) -> CGFloat = { $0 },
        onDragMoveEnded: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.item = item
        self.edge = edge
        self.pageCount = pageCount
        self.totalHeight = totalHeight
        self.store = store
        self.isStackTargetHighlighted = isStackTargetHighlighted
        self.isDraggingThis = isDraggingThis
        self.onboardingStackRole = onboardingStackRole
        self.onDragMoveChanged = onDragMoveChanged
        self.onDragMoveEnded = onDragMoveEnded
    }

    public var body: some View {
        let spanH = max(CGFloat(item.spanH), 22.0)
        let safeTotalH = max(Double(totalHeight), 400.0)
        let activelyDragging = isDraggingThis || isMovingPod

        ZStack {
            capsuleCard(spanH: spanH, safeTotalH: safeTotalH)
            statusBadge
        }
        .scaleEffect(activelyDragging ? 1.03 : 1.0)
        .offset(y: activelyDragging ? dragVisualOffsetY : 0)
        .fontDesign(tokens.fontDesign)
        .onAppear {
            let shouldPulse = isStackTargetHighlighted || onboardingStackRole == .target
            guard PurahMotionPolicy.allowsAmbientAnimation(reduceMotion: reduceMotion) else {
                // Static emphasis instead of a forever-pulsing outline.
                isPulseOn = shouldPulse
                arrowBounce = false
                return
            }
            if shouldPulse {
                withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) {
                    isPulseOn = true
                }
            }
            withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) {
                arrowBounce = true
            }
        }
        .onChange(of: isStackTargetHighlighted) { _, highlighted in
            guard PurahMotionPolicy.allowsAmbientAnimation(reduceMotion: reduceMotion) else {
                isPulseOn = highlighted || onboardingStackRole == .target
                return
            }
            if highlighted || onboardingStackRole == .target {
                withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) {
                    isPulseOn = true
                }
            } else {
                isPulseOn = false
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
    }

    private var isSharedStacked: Bool {
        pod.majorGroupId != nil && store.isInSharedMajorPod(podId: pod.id)
    }

    private func capsuleCard(spanH: CGFloat, safeTotalH: Double) -> some View {
        let isTargetPulsing = isStackTargetHighlighted || onboardingStackRole == .target
        let strokeTint = isTargetPulsing ? tokens.warningAccent : (isSharedStacked ? tokens.warningAccent : podColor)

        return VStack(alignment: .leading, spacing: 0) {
            // Entire upper body is draggable for moving & stacking (excludes bottom 12pt resize grip bar)
            VStack(alignment: .leading, spacing: 0) {
                podHeaderRow(spanH: spanH)

                // Row 2: Compact Action Controls (shown when item.spanH >= 42)
                if spanH >= 42 {
                    podActionRow
                }

                // Row 3: Dedicated Structure & Decompose Tools (shown when item.spanH >= 64, prevents truncation)
                if spanH >= 64 {
                    podStructureRow
                }

                podDecomposeSection

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .onHover { hovering in
                isBodyHovered = hovering
                if hovering {
                    (isMovingPod ? NSCursor.closedHand : NSCursor.openHand).set()
                } else if !isMovingPod {
                    NSCursor.arrow.set()
                }
            }
            .gesture(podMoveGesture())

            podResizeGrip(safeTotalH: safeTotalH)
        }
        .frame(width: 198, height: spanH, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(podColor.opacity(isDark ? 0.14 : 0.08))
        )
        .liquidCardBackground(cornerRadius: cardRadius, strokeColor: strokeTint)
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(
                    isTargetPulsing
                        ? tokens.warningAccent.opacity(isPulseOn ? 1.0 : 0.65)
                        : (isSharedStacked ? tokens.warningAccent.opacity(0.9) : podColor.opacity(0.85)),
                    lineWidth: isTargetPulsing ? (isPulseOn ? 3.0 : 2.3) : 1.4
                )
        )
        .shadow(
            color: isTargetPulsing ? tokens.warningAccent.opacity(isPulseOn ? 0.85 : 0.45) : .clear,
            radius: isTargetPulsing ? 10 : 0
        )
        .purahContextMenu(store: store) {
            SculptorPodContextMenu.entries(
                for: pod,
                edge: edge,
                pageCount: pageCount,
                isStacked: isSharedStacked,
                store: store
            )
        }
    }

    /// Row 1: plugin identity and the unmount button.
    private func podHeaderRow(spanH: CGFloat) -> some View {
        HStack(spacing: 5) {
            Image(systemName: pod.systemIcon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(podColor)

            Text(pod.name)
                .font(tokens.displayFont(size: 11, weight: .bold))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)

            Spacer(minLength: 2)

            Text(String(format: "sculptor.spanHeight".localized, Int(item.spanH)))
                .font(tokens.monoFont(size: 9, weight: .semibold))
                .foregroundColor(podColor)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(
                    Capsule()
                        .fill(podColor.opacity(0.18))
                )

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.unmountPod(id: pod.id)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(tokens.dangerAccent.opacity(0.9))
            }
            .buttonStyle(.tactile)
            .help(String(format: "help.unmountFromRail".localized, pod.name))
            .accessibilityLabel(String(format: "help.unmountFromRail".localized, pod.name))
        }
        .padding(.horizontal, 8)
        .padding(.top, spanH >= 42 ? 6 : 3)
        .padding(.bottom, 2)
    }

    /// Row 2: reorder, magnetic snap, fill-rail, page assignment, throw to the
    /// opposite rail.
    private var podActionRow: some View {
        let oppositeEdge: MountEdge = edge == .left ? .right : .left
        let moveOtherLabel = String(
            format: "help.moveOtherRail".localized,
            pod.name,
            SculptorPodContextMenu.railDirectionName(for: oppositeEdge)
        )

        let canMoveUp = store.canMovePod(id: pod.id, direction: .up)
        let canMoveDown = store.canMovePod(id: pod.id, direction: .down)

        return HStack(spacing: 4) {
            // Move Up
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.movePodInOrder(id: pod.id, direction: .up)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("↑")
                    .font(tokens.monoFont(size: 9, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .frame(width: 18, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlElevatedFill)
                    )
                    .opacity(canMoveUp ? 1.0 : 0.35)
            }
            .buttonStyle(.tactile)
            .disabled(!canMoveUp)
            .help("help.moveUp".localized)
            .accessibilityLabel("help.moveUp".localized)

            // Move Down
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.movePodInOrder(id: pod.id, direction: .down)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("↓")
                    .font(tokens.monoFont(size: 9, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .frame(width: 18, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlElevatedFill)
                    )
                    .opacity(canMoveDown ? 1.0 : 0.35)
            }
            .buttonStyle(.tactile)
            .disabled(!canMoveDown)
            .help("help.moveDown".localized)
            .accessibilityLabel("help.moveDown".localized)

            // Snap to Predecessor if gap exists
            if store.hasGapAbove(id: pod.id) {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.snapPod(id: pod.id, to: .predecessor)
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(accentInk)
                        .frame(width: 19, height: 17)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.primaryAccent.opacity(0.22))
                        )
                }
                .buttonStyle(.tactile)
                .help("help.snapToPodAbove".localized)
                .accessibilityLabel("help.snapToPodAbove".localized)
            }

            // Fill Rail
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.fillRail(podId: pod.id)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("↕")
                    .font(tokens.bodyFont(size: 9, weight: .bold))
                    .foregroundColor(podColor)
                    .frame(width: 18, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(podColor.opacity(0.18))
                    )
            }
            .buttonStyle(.tactile)
            .help("help.expandRailSpace".localized)
            .accessibilityLabel("help.expandRailSpace".localized)

            // Page Assignment Menu (popover so it is never clipped by capsuleCard)
            let maxPage = max(pageCount, pod.pageIndex + 1)
            PurahDropdown(
                entries: SculptorPodContextMenu.pageEntries(for: pod, maxPage: maxPage, store: store),
                presentation: .popover(arrowEdge: edge == .left ? .trailing : .leading),
                panelWidth: 150,
                panelMaxHeight: 260
            ) {
                Text("P\(pod.pageIndex + 1) ▾")
                    .font(tokens.monoFont(size: 8.5, weight: .bold))
                    .foregroundColor(accentInk)
                    .padding(.horizontal, 4)
                    .frame(height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.primaryAccent.opacity(0.18))
                    )
            }
            .fixedSize()
            .help("help.moveToPage".localized)
            .accessibilityLabel("help.moveToPage".localized)

            Spacer(minLength: 0)

            // Throw to Opposite Rail
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.movePod(id: pod.id, to: oppositeEdge)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("⇄")
                    .font(tokens.bodyFont(size: 9, weight: .bold))
                    .foregroundColor(warningInk)
                    .frame(width: 19, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.warningAccent.opacity(0.18))
                    )
            }
            .buttonStyle(.tactile)
            .help(moveOtherLabel)
            .accessibilityLabel(moveOtherLabel)
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
    }

    /// Row 3: split / stack / decompose, for pods tall enough to show them
    /// without truncation.
    private var podStructureRow: some View {
        HStack(spacing: 5) {
            // Split / Stack buttons
            if pod.majorGroupId != nil {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.splitPodFromMajorGroup(id: pod.id)
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    Text("sculptor.splitEmoji".localized)
                        .font(tokens.bodyFont(size: 8, weight: .bold))
                        .foregroundColor(warningInk)
                        .padding(.horizontal, 4)
                        .frame(height: 17)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.warningAccent.opacity(0.20))
                        )
                }
                .buttonStyle(.tactile)
                .fixedSize()
                .help("help.splitFromMajorPod".localized)
                .accessibilityLabel("help.splitFromMajorPod".localized)
            }

            if store.canMergePodWithNext(id: pod.id) {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.mergePodWithNext(id: pod.id)
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    Text("sculptor.stackEmoji".localized)
                        .font(tokens.bodyFont(size: 8, weight: .bold))
                        .foregroundColor(accentInk)
                        .padding(.horizontal, 4)
                        .frame(height: 17)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.primaryAccent.opacity(0.18))
                        )
                }
                .buttonStyle(.tactile)
                .fixedSize()
                .help("help.stackWithBelow".localized)
                .accessibilityLabel("help.stackWithBelow".localized)
            }

            // Decompose toggle button
            // Capability-driven: any pod whose plugin supports a
            // stepped mode gets the toggle, built-in or not.
            let isDecomposablePod = PluginRegistry.shared.plugin(for: pod.id)?
                .supportedDrawerModes.contains(.stepped) ?? false
            if isDecomposablePod && !isSharedStacked {
                let isDecomp = store.isPodDecomposed(pod.id)
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.togglePodDecomposedInSculptor(podId: pod.id)
                        store.triggerControlHaptic(.levelChange)
                    }
                } label: {
                    Text(isDecomp ? "onboarding.step2.capsuleButton.bar".localized : "onboarding.step2.capsuleButton.chips".localized)
                        .font(tokens.bodyFont(size: 8, weight: .bold))
                        .foregroundColor(isDecomp ? accentInk : tokens.hudSecondaryInk)
                        .padding(.horizontal, 5)
                        .frame(height: 17)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(isDecomp ? tokens.primaryAccent.opacity(isDark ? 0.20 : 0.14) : tokens.controlFill)
                        )
                }
                .buttonStyle(.tactile)
                .fixedSize()
                .help("help.toggleDecomposition".localized)
                .accessibilityLabel("help.toggleDecomposition".localized)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
    }

    /// Onboarding Step 2 hero spotlight callout, or the decomposed chip preview.
    @ViewBuilder
    private var podDecomposeSection: some View {
        let isDecomposable = PluginRegistry.shared.plugin(for: pod.id)?
            .supportedDrawerModes.contains(.stepped) ?? false
        let isOnboardingStep2Decomp = (store.isOnboardingGuideActive && store.onboardingStep == .coreGrammar && store.onboardingActiveGrammarSubstep == "decompose" && isDecomposable && !isSharedStacked)

        if isOnboardingStep2Decomp {
            onboardingDecomposeCallout
        } else if store.isPodDecomposed(pod.id) && !isSharedStacked {
            decomposedChipPreview
        }
    }

    @ViewBuilder
    private var onboardingDecomposeCallout: some View {
        let isDecomp = store.isPodDecomposed(pod.id)
        let arrowFill = isDecomp ? palette.secondaryAccent : tokens.warningAccent
        let heroFill = isDecomp ? tokens.successAccent : tokens.warningAccent

        VStack(spacing: 5) {
            // Animated Bouncing Arrow Badge Callout
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 9.5, weight: .bold))
                Text("onboarding.step2.arrowPrompt".localized)
                    .font(tokens.displayFont(size: 9, weight: .heavy))
                    .lineLimit(1)
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 9.5, weight: .bold))
            }
            .foregroundColor(arrowFill.contrastingSolidInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(arrowFill)
            )
            .overlay(
                Capsule()
                    .stroke(tokens.innerSpecularBorder, lineWidth: arrowBounce ? 1.8 : 0.8)
            )
            .shadow(color: arrowFill.opacity(arrowBounce ? 0.9 : 0.4), radius: arrowBounce ? 8 : 3)
            .offset(y: arrowBounce ? 3 : -3)
            .padding(.top, 4)

            // Full-width Glowing Hero Toggle Button
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.togglePodDecomposedInSculptor(podId: pod.id)
                    store.triggerControlHaptic(.levelChange)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isDecomp ? "rectangle.grid.1x2.fill" : "rectangle.portrait.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(isDecomp ? "onboarding.step2.heroButton.toBar".localized : "onboarding.step2.heroButton.toChips".localized)
                        .font(tokens.displayFont(size: 10, weight: .heavy))
                        .lineLimit(1)
                }
                .foregroundColor(heroFill.contrastingSolidInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(heroFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(tokens.innerSpecularBorder, lineWidth: arrowBounce ? 2.2 : 1.0)
                )
                .shadow(color: heroFill.opacity(arrowBounce ? 0.9 : 0.4), radius: arrowBounce ? 10 : 4)
                .scaleEffect(arrowBounce ? 1.04 : 0.98)
            }
            .buttonStyle(.tactile)
            .help("help.toggleDecomposition".localized)
            .accessibilityLabel("help.toggleDecomposition".localized)
            .padding(.horizontal, 10)

            if isDecomp {
                onboardingSampleChips
            }
        }
    }

    /// Illustrative chips shown only while the onboarding decomposition demo is
    /// on screen. These are sample labels, not live plugin data.
    private var onboardingSampleChips: some View {
        let subChips = SculptorChipPreviewCatalog.onboardingSampleChips(forPodId: pod.id)

        return VStack(spacing: 3) {
            ForEach(Array(subChips.enumerated()), id: \.offset) { _, chip in
                HStack(spacing: 4) {
                    Image(systemName: chip.icon)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(podColor)
                    Text("·")
                        .font(tokens.bodyFont(size: 8, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.4))
                    Text(chip.label)
                        .font(tokens.monoFont(size: 8, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.9))
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 7.5))
                        .foregroundColor(tokens.successAccent.opacity(0.8))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.hudPrimaryInk.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(podColor.opacity(0.35), lineWidth: 0.5)
                        )
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
    }

    private func livePreviewChipTitles() -> [String] {
        if let plugin = PluginRegistry.shared.plugin(for: pod.id) {
            let previewContext = PurahPluginContext(
                pod: pod,
                edge: edge,
                railWidth: CGFloat(store.railBarWidth),
                slotHeight: max(CGFloat(item.spanH), 36.0),
                drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
                isExpanded: false,
                isPinned: false,
                accentColor: podColor,
                palette: palette,
                store: store,
                requestExpand: {},
                requestDismiss: {},
                togglePin: {},
                alertStyle: .subtleGlow
            )
            let titles = plugin.steppedItems(context: previewContext)
                .filter { !PurahPluginSubItem.isMoreItemsID($0.id) }
                .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !titles.isEmpty {
                return Array(titles.prefix(3))
            }
        }
        return SculptorChipPreviewCatalog.fallbackChipTitles(forPodId: pod.id, podName: pod.name)
    }

    private var decomposedChipPreview: some View {
        let chips = livePreviewChipTitles()
        return HStack(spacing: 3) {
            ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                Text(chip)
                    .font(tokens.monoFont(size: 7.5, weight: .bold))
                    .foregroundColor(podColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: min(controlRadius, 3.5), style: .continuous)
                            .fill(podColor.opacity(0.20))
                            .overlay(
                                RoundedRectangle(cornerRadius: min(controlRadius, 3.5), style: .continuous)
                                    .stroke(podColor.opacity(0.5), lineWidth: 0.5)
                            )
                    )
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
    }

    private func podMoveGesture() -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if !isMovingPod {
                    isMovingPod = true
                    NSCursor.closedHand.set()
                }
                dragVisualOffsetY = onDragMoveChanged(value.translation.height)
            }
            .onEnded { value in
                isMovingPod = false
                dragVisualOffsetY = 0.0
                (isBodyHovered ? NSCursor.openHand : NSCursor.arrow).set()
                onDragMoveEnded(value.translation.height)
            }
    }

    /// Bottom Resize Grip Bar (12pt tall, wired to `sculptResizeCluster`).
    private func podResizeGrip(safeTotalH: Double) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(height: 12)

            Capsule()
                .fill(isResizeHovered ? tokens.hudPrimaryInk : podColor.opacity(0.85))
                .frame(width: isResizeHovered ? 44 : 32, height: 3.5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 12)
        .contentShape(Rectangle())
        .onHover { hovering in
            isResizeHovered = hovering
            if hovering {
                NSCursor.resizeUpDown.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if resizeInitialVisualSpan == nil {
                        resizeInitialVisualSpan = item.spanH
                        lastResizeHapticStep = 0
                    }
                    let deltaY = Double(value.translation.height)
                    let step = Int(deltaY / 20.0)
                    if step != lastResizeHapticStep {
                        lastResizeHapticStep = step
                        store.triggerControlHaptic(.alignment)
                    }
                    let baseSpan = resizeInitialVisualSpan ?? item.spanH
                    store.sculptResizeCluster(
                        anchorPodId: pod.id,
                        desiredVisualSpan: baseSpan + deltaY,
                        totalHeight: safeTotalH
                    )
                }
                .onEnded { _ in
                    resizeInitialVisualSpan = nil
                    lastResizeHapticStep = 0
                }
        )
        .help("help.dragResizeScale".localized)
        .accessibilityLabel("help.dragResizeScale".localized)
    }

    /// Drag-target / onboarding hint floating over the capsule.
    @ViewBuilder
    private var statusBadge: some View {
        if isStackTargetHighlighted {
            Text("sculptor.stackHint".localized)
                .font(tokens.displayFont(size: 9.5, weight: .bold))
                .foregroundColor(tokens.warningAccent.contrastingSolidInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(tokens.warningAccent))
                .shadow(color: tokens.contactShadow, radius: 5)
        } else if onboardingStackRole == .target {
            Text("onboarding.step3.targetBadge".localized)
                .font(tokens.displayFont(size: 8.5, weight: .bold))
                .foregroundColor(tokens.warningAccent.contrastingSolidInk)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(tokens.warningAccent))
                .shadow(color: tokens.contactShadow, radius: 5)
        } else if onboardingStackRole == .source {
            Text("onboarding.step3.sourceBadge".localized)
                .font(tokens.displayFont(size: 8.5, weight: .bold))
                .foregroundColor(tokens.primaryAccent.contrastingSolidInk)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(tokens.primaryAccent))
                .shadow(color: tokens.contactShadow, radius: 5)
        } else if store.isOnboardingGuideActive && store.onboardingStep == .coreGrammar && store.onboardingActiveGrammarSubstep == "decompose" && (pod.id == "vitals" || pod.id == "scripts") {
            Text("onboarding.step2.capsuleCallout".localized)
                .font(tokens.displayFont(size: 8, weight: .bold))
                .foregroundColor(tokens.primaryAccent.contrastingSolidInk)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(tokens.primaryAccent))
                .shadow(color: tokens.contactShadow, radius: 4)
        }
    }
}
