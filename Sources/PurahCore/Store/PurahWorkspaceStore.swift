// Sources/PurahCore/Store/PurahWorkspaceStore.swift
import Foundation
import AppKit
import SwiftUI
import Observation

/// Central workspace state coordinator for Purah's ambient edge rails.
///
/// Domain-specific state and algorithms live in focused collaborators and
/// extensions:
/// - `PurahAlertStore` / `+Alerts`: attention alerts, quiet hours, sensory feedback
/// - `PurahOnboardingStore` / `+Onboarding`: interactive guide & rehearsal engine
/// - `PurahMediaDisplayStore` / `+Media`: live plugin feeds & cached plugin settings
/// - `PurahDrawerStateStore` / `+DrawerState`: hover, pinning, drawer activation, overlay hit frames
/// - `PurahLayoutCache` / `+Layout`: sizing budgets, pagination, physical layout solver
/// - `+Sculptor`: Live Rail Sculptor, major-pod stacks, auto-layout & range solving
/// - `+Profiles`: context profiles & frontmost-app switching
/// - `+RailOrdering`: pod reordering & magnetic snapping
/// - `+Persistence`: UserDefaults persistence & factory reset
@Observable
@MainActor
public final class PurahWorkspaceStore {
    // MARK: - Focused Collaborator Sub-Stores

    public let alerts = PurahAlertStore()
    public let onboarding = PurahOnboardingStore()
    public let mediaDisplay = PurahMediaDisplayStore()
    public let drawerState = PurahDrawerStateStore()
    @ObservationIgnored let layoutCache = PurahLayoutCache()

    // MARK: - Core Rail & Pod State

    public var pods: [SlotPod] = [] {
        didSet { invalidateLayoutCache() }
    }

    public var isDynamicBreathingEnabled: Bool = true {
        didSet { invalidateLayoutCache() }
    }

    public var railBarWidth: Double = 4.0
    public var customPodColors: [String: String] = [:]
    public var customPodWidths: [String: Double] = [:]

    public var railWidth: Double {
        Double(railBarWidth)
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
    var preSculptPodsSnapshot: [SlotPod]? = nil
    @ObservationIgnored var isSettingPodPage: Bool = false

    public var hotKeyShortcut: HotKeyShortcut = .defaultShortcut
    public var sculptorHotKeyShortcut: HotKeyShortcut = .defaultSculptorShortcut
    public var isAIQuickAskHotKeyEnabled: Bool = true
    public var aiQuickAskHotKeyShortcut: HotKeyShortcut = .defaultAIQuickAskShortcut

    // Multi-display behavior
    public var displayTargetMode: DisplayTargetMode = .followCursor

    // Edge Trigger Mode (Hover Dwell vs Push Force - Mutually Exclusive)
    public var edgeTriggerMode: EdgeTriggerMode = .hoverDwell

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

    // MARK: - Context Profiles Backing Storage

    /// Profiles live in the primary file so the observable store keeps its
    /// stored property here; `+Profiles` owns the editing & switching API.
    package var _contextProfiles: ContextProfileStore = ContextProfileStore()

    /// Whether the frontmost app is allowed to change the active profile.
    public var isAppProfileSwitchingEnabled: Bool = false

    /// A switch that arrived while the rail was busy.
    @ObservationIgnored
    public internal(set) var pendingProfileId: UUID?

    @ObservationIgnored
    var isApplyingProfile = false

    @ObservationIgnored
    var isWritingBackProfile = false

    // MARK: - Host & Window Coordinator Callbacks

    @ObservationIgnored
    public var onToast: ((String, String?) -> Void)? = nil
    @ObservationIgnored
    public var onAlertToast: ((String, String?) -> Void)? = nil
    @ObservationIgnored
    public var onAlertSound: ((String) -> Void)? = nil
    /// Non-SwiftUI callback invoked by `dismissActiveDrawer()` so a floating
    /// `PurahContextMenuController` panel closes in lockstep with its drawer.
    public var onDismissContextMenu: (@MainActor () -> Void)? = nil
    @ObservationIgnored
    public var onDismissPreviewPanel: (@MainActor () -> Void)? = nil
    @ObservationIgnored
    public var onLiveRailEditingChanged: (@MainActor (Bool) -> Void)?
    @ObservationIgnored
    public var onRequestOpenPluginSettings: (@MainActor (String) -> Void)?
    @ObservationIgnored
    public var onRequestOpenPermissionsSettings: (@MainActor () -> Void)?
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
    @ObservationIgnored
    public var onAIQuickAskHotKeySettingsChanged: (@MainActor () -> Void)?

    /// Overrides the screen height the layout maths assume (test seam).
    @ObservationIgnored
    public var overriddenScreenHeight: CGFloat?

    // MARK: - Capability Providers & Plugin Market

    @ObservationIgnored
    var capabilityProviders: [String: any PurahPodCapabilityProvider] = [:]

    @ObservationIgnored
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

    // MARK: - External Pod Decomposition State

    // Observable so toggling an external plugin between composite bar and
    // stepped chips immediately updates both PodSettingsPage and the edge rail.
    private var externalDecomposedStates: [String: Bool] = [:]
    private static let externalDecomposedKey = "purah.externalDecomposedStates"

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

    func removeExternalDecomposedStates(for ids: [String]) {
        for id in ids {
            externalDecomposedStates.removeValue(forKey: id)
        }
        userDefaults.set(externalDecomposedStates, forKey: Self.externalDecomposedKey)
    }

    // MARK: - Persistence Backing & Test Detection

    /// Debounce handle for layout persistence. Stays in the class: an
    /// extension cannot hold stored properties.
    @ObservationIgnored var debouncedSaveTask: Task<Void, Never>? = nil

    let userDefaults: UserDefaults

    public static var isTestingEnvironment: Bool {
        NSClassFromString("XCTest") != nil ||
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
        ProcessInfo.processInfo.arguments.contains(where: { $0.contains("swiftpm-testing-helper") || $0.contains("xctest") })
    }

    // MARK: - Initialization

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
        registerCapabilityProvider(
            DefaultCompositeCapabilityProvider(
                podId: "music",
                minHeight: 110.0,
                adaptiveWidth: 360.0,
                preferredHeight: 295.0,
                widthBounds: PurahDrawerWidthBounds(minimum: 300.0, maximum: 480.0)
            )
        )
        registerCapabilityProvider(
            DefaultCompositeCapabilityProvider(
                podId: "shelf",
                minHeight: 130.0,
                adaptiveWidth: 360.0,
                preferredHeight: 250.0,
                widthBounds: PurahDrawerWidthBounds(minimum: 300.0, maximum: 480.0)
            )
        )
        registerCapabilityProvider(
            DefaultCompositeCapabilityProvider(
                podId: "notes",
                minHeight: 130.0,
                adaptiveWidth: 400.0,
                preferredHeight: 280.0,
                widthBounds: PurahDrawerWidthBounds(minimum: 300.0, maximum: 560.0)
            )
        )
        registerCapabilityProvider(
            DefaultCompositeCapabilityProvider(
                podId: "terminal",
                minHeight: 120.0,
                adaptiveWidth: 520.0,
                preferredHeight: 280.0,
                widthBounds: PurahDrawerWidthBounds(minimum: 420.0, maximum: 560.0)
            )
        )
        registerCapabilityProvider(DefaultClipboardCapabilityProvider())
    }

    // MARK: - Core Workspace Helpers

    public func setDynamicBreathingEnabled(_ enabled: Bool) {
        isDynamicBreathingEnabled = enabled
        if isOnboardingGuideActive {
            onboardingDidCreateStack = true
        }
        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    public func toggleFreezeRails() {
        isRailsFrozen.toggle()
    }

    public func openPluginSettings(id: String) {
        onRequestOpenPluginSettings?(id)
    }

    public func openPermissionsSettings() {
        onRequestOpenPermissionsSettings?()
    }

    public func defaultColorHex(for podId: String) -> String {
        pods.first(where: { $0.id == podId })?.defaultColorHex ?? "#00F5D4"
    }

    public func podColorHex(for podId: String) -> String {
        customPodColors[podId] ?? defaultColorHex(for: podId)
    }

    public func setPodColorHex(podId: String, hex: String) {
        customPodColors[podId] = hex
        scheduleSavePersistentState()
    }

    public static func defaultPods() -> [SlotPod] {
        [
            // Left Rail (top to bottom): vitals, shelf, clipboard, notes
            SlotPod(id: "vitals", name: "Vitals", systemIcon: "waveform.path.ecg", edge: .left, range: .init(start: 0.02, length: 0.250), ambientStyle: .progressTimeline, preferredZone: .glance, ergonomicWeight: 35, minLength: 0.18, isEnabled: true, defaultColorHex: "#00E5A3"),
            SlotPod(id: "shelf", name: "Shelf", systemIcon: "tray.fill", edge: .left, range: .init(start: 0.279, length: 0.233), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 35, minLength: 0.16, isEnabled: true, defaultColorHex: "#2ED573", majorGroupId: "major_left_default"),
            SlotPod(id: "clipboard", name: "Clipboard", systemIcon: "doc.on.clipboard.fill", edge: .left, range: .init(start: 0.521, length: 0.222), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 20, minLength: 0.08, isEnabled: true, drawerWidth: 380, defaultColorHex: "#FF9F0A", majorGroupId: "major_left_default"),
            SlotPod(id: "notes", name: "Notes", systemIcon: "note.text", edge: .left, range: .init(start: 0.752, length: 0.228), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 30, minLength: 0.12, isEnabled: true, drawerWidth: 400, defaultColorHex: "#FFD166", majorGroupId: "major_left_default"),

            // Right Rail (top to bottom): calendar, todo, ai, terminal, music, scripts
            SlotPod(id: "calendar", name: "Calendar", systemIcon: "calendar", edge: .right, range: .init(start: 0.02, length: 0.169), ambientStyle: .progressTimeline, preferredZone: .glance, ergonomicWeight: 40, minLength: 0.15, isEnabled: true, defaultColorHex: "#FF5A60", majorGroupId: "major_right_top"),
            SlotPod(id: "todo", name: "Todos", systemIcon: "checklist", edge: .right, range: .init(start: 0.193, length: 0.191), ambientStyle: .segmentGauge, preferredZone: .glance, ergonomicWeight: 35, minLength: 0.15, isEnabled: true, defaultColorHex: "#FF9E0A", majorGroupId: "major_right_top"),
            SlotPod(id: "ai", name: "AI", systemIcon: "sparkles", edge: .right, range: .init(start: 0.389, length: 0.196), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 38, minLength: 0.18, isEnabled: true, drawerWidth: 420, defaultColorHex: "#A855F7"),
            SlotPod(id: "terminal", name: "Terminal", systemIcon: "apple.terminal.fill", edge: .right, range: .init(start: 0.600, length: 0.114), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 25, minLength: 0.11, isEnabled: true, drawerWidth: 520, defaultColorHex: "#00F5D4", majorGroupId: "major_right_bottom"),
            SlotPod(id: "music", name: "Music", systemIcon: "waveform", edge: .right, range: .init(start: 0.728, length: 0.120), ambientStyle: .waveLevelMeter, preferredZone: .quickFlick, ergonomicWeight: 25, minLength: 0.11, isEnabled: true, drawerWidth: 360, defaultColorHex: "#FF2D55", majorGroupId: "major_right_bottom"),
            SlotPod(id: "scripts", name: "Scripts", systemIcon: "terminal.fill", edge: .right, range: .init(start: 0.862, length: 0.118), ambientStyle: .ghostDot, preferredZone: .quickFlick, ergonomicWeight: 30, minLength: 0.11, isEnabled: true, defaultColorHex: "#6C5CE7", majorGroupId: "major_right_bottom")
        ]
    }
}
