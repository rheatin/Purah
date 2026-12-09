// Sources/PurahCore/Store/PurahWorkspaceStore+RailOrdering.swift
import Foundation

/// Rail ordering and magnetic snapping.
///
/// Pure layout intent: which pod may move where, and where it snaps to. Split
/// out of `PurahWorkspaceStore` so the store's file stays about state.

extension PurahWorkspaceStore {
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
}
