// Sources/PurahCore/Store/PurahDrawerStateStore.swift
import Foundation
import CoreGraphics
import Observation

/// Focused `@Observable` collaborator owning high-frequency hover, drawer
/// activation, pinning, and transient floating-overlay hit-region state.
///
/// Extracted from `PurahWorkspaceStore` so cursor hover churn and transient
/// overlay frames are cleanly encapsulated from persistent rail configuration.
@Observable
@MainActor
public final class PurahDrawerStateStore {
    public var activeDrawerPodId: String? = nil
    public var activeDrawerItemId: String? = nil
    public var hoveredPodId: String? = nil

    @ObservationIgnored var pendingHoverPodId: String? = nil

    /// Test-only opt-in to exercise the production Frame-0 -> Frame-1 `DispatchQueue.main.async`
    /// drawer activation path even when `PurahWorkspaceStore.isTestingEnvironment` is true.
    @ObservationIgnored public var forcesAsyncFrameSplitForTesting: Bool = false

    public var isDrawerPinned: Bool = false

    @ObservationIgnored var pinnedRevision: UInt64 = 0
    public var pinnedDrawerItemIds: Set<String> = [] {
        didSet { pinnedRevision &+= 1 }
    }

    public var isDraggingFromDrawer: Bool = false

    /// Pod id currently under an active system/in-app drag near a rail edge.
    public var dragHoveredPodId: String? = nil

    /// Edges currently receiving an active drag hover so the rail drop corridor
    /// widens from 8pt to 28pt without altering resting hit-testing.
    public var railDragInteractiveEdges: Set<MountEdge> = []

    /// Transient hold window keeping a freshly delivered handoff target drawer
    /// visible until the user moves into it or the hold expires.
    @ObservationIgnored public var handoffActivationHoldUntil: Date? = nil
    @ObservationIgnored public var handoffActivationHoldEdge: MountEdge? = nil
    @ObservationIgnored public var handoffActivationHoldPodId: String? = nil

    public var activePreviewScreenFrame: CGRect? = nil

    /// An open in-drawer dropdown can extend past its drawer card. While it
    /// does, that transient panel is part of the interactive hit region too.
    public var activeDropdownScreenFrame: CGRect? = nil

    /// A themed right-click menu lives in its own floating panel, outside the
    /// rail window. The edge monitor has to count it as interactive for the
    /// same reason it counts an open dropdown.
    public var activeContextMenuScreenFrame: CGRect? = nil

    public init() {}
}
