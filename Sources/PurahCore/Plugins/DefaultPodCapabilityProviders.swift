// Sources/PurahCore/Plugins/DefaultPodCapabilityProviders.swift
//
// Pre-`bindStore` and headless `PurahCore` fallback capability bridges.
// In live app sessions, `PluginRegistry.bindStore` overwrites each entry with
// the real `PurahPodPlugin` instance; `setDecomposed(_:store:)` here mutates
// only store-level fallback flags and self-heals on plugin mount.
import Foundation
import AppKit

@MainActor
struct DefaultCalendarCapabilityProvider: PurahPodCapabilityProvider {
    let podId: String = "calendar"
    var isDecomposed: Bool { true }
    var decomposedPolicy: PurahDecomposedPolicy { .calendarDefault }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: podId) { return false }
        return store.calendarOverflowStrategy != .continuousStream
    }

    func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        store.calendarOverflowStrategy = decomposed ? .smartFold : .continuousStream
    }

    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        if !isDecomposed(store: store) || store.isInSharedMajorPod(podId: "calendar") {
            return 360.0
        }
        return 310.0
    }

    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 300.0, maximum: 480.0)
    }

    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        max(minimumDrawerHeight(store: store), 260.0)
    }

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) || store.calendarOverflowStrategy == .continuousStream || store._calendarEvents.isEmpty {
            return 140.0
        }
        let maxEvents = max(store.calendarMaxRailEvents, 1)
        let minChipH: CGFloat = 40.0
        let spacing: CGFloat = 2.5
        let totalSpacing = CGFloat(maxEvents - 1) * spacing
        return CGFloat(maxEvents) * minChipH + totalSpacing
    }

    func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        store._calendarEvents.contains { store.isItemPinned(id: $0.id) }
    }

    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        store._calendarEvents.contains { $0.id == itemId }
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return store._calendarEvents.count
    }

    func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard store._calendarEvents.indices.contains(index) else { return nil }
        return store._calendarEvents[index].id
    }

    func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard store._calendarEvents.indices.contains(index) else { return nil }
        return store._calendarEvents[index].title
    }
}

@MainActor
struct DefaultTodoCapabilityProvider: PurahPodCapabilityProvider {
    let podId: String = "todo"
    var isDecomposed: Bool { true }
    var decomposedPolicy: PurahDecomposedPolicy { .todoDefault }

    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 340.0 }
    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 280.0, maximum: 460.0)
    }
    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: podId) { return false }
        return true
    }
    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        max(minimumDrawerHeight(store: store), 250.0)
    }
    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) || store._todos.filter({ !$0.isCompleted }).isEmpty {
            return 130.0
        }
        let maxTasks = max(store.todoMaxRailTasks, 1)
        let minChipH: CGFloat = 32.0
        let spacing: CGFloat = 2.5
        let totalSpacing = CGFloat(maxTasks - 1) * spacing
        return CGFloat(maxTasks) * minChipH + totalSpacing
    }

    func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        store._todos.contains { store.isItemPinned(id: $0.id) }
    }

    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        store._todos.contains { $0.id == itemId }
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return min(store._todos.count, store.todoMaxRailTasks)
    }

    func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard index < store.todoMaxRailTasks, store._todos.indices.contains(index) else { return nil }
        return store._todos[index].id
    }

    func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard index < store.todoMaxRailTasks, store._todos.indices.contains(index) else { return nil }
        return store._todos[index].title
    }
}

@MainActor
struct DefaultVitalsCapabilityProvider: PurahPodCapabilityProvider {
    let podId: String = "vitals"
    var isDecomposed: Bool { true }
    var decomposedPolicy: PurahDecomposedPolicy { .vitalsDefault }

    func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        PurahDecomposedPolicy(
            maxRailItems: max(store._vitalsEnabledMetrics.count, 1),
            minChipHeight: 56.0,
            maxChipHeight: 185.0,
            spacing: 2.5,
            overflowStrategy: .truncate
        )
    }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: podId) { return false }
        return store._isVitalsDecomposed
    }

    func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        store._isVitalsDecomposed = decomposed
    }

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) {
            // Match HardwareVitalsPlugin's composite floor. The fallback used
            // to sit at the preferred 300pt because composite was never a
            // default; a fresh install is composite now, and a 300pt rail bar
            // would make the pod impossible to shorten to its drawer.
            return 140.0
        }
        let count = max(store._vitalsEnabledMetrics.count, 1)
        return CGFloat(count) * 56.0 + CGFloat(count - 1) * 2.5
    }

    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        // HardwareVitalsPlugin opens its expanded drawer at 300pt so the
        // process list is readable; the fallback must not undercut it.
        max(minimumDrawerHeight(store: store), 300.0)
    }

    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        400.0
    }

    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 360.0, maximum: 520.0)
    }

    func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        store._vitalsEnabledMetrics.contains { store.isItemPinned(id: "vitals-\($0.rawValue)") }
    }

    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        itemId.hasPrefix("vitals-")
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return store._vitalsEnabledMetrics.count
    }

    func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard store._isVitalsDecomposed, store._vitalsEnabledMetrics.indices.contains(index) else { return nil }
        return "vitals-\(store._vitalsEnabledMetrics[index].rawValue)"
    }

    func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard store._isVitalsDecomposed, store._vitalsEnabledMetrics.indices.contains(index) else { return nil }
        return store._vitalsEnabledMetrics[index].displayName
    }
}

@MainActor
struct DefaultScriptsCapabilityProvider: PurahPodCapabilityProvider {
    let podId: String = "scripts"
    var isDecomposed: Bool { true }
    var decomposedPolicy: PurahDecomposedPolicy { .scriptsDefault }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: podId) { return false }
        return store._isScriptsDecomposed
    }

    func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        store._isScriptsDecomposed = decomposed
    }

    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        if !isDecomposed(store: store) || store.isInSharedMajorPod(podId: "scripts") {
            return 360.0
        }
        return 300.0
    }

    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 300.0, maximum: 480.0)
    }

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) {
            return 160.0
        }
        let count = max(store.scriptsEnabledActions.count, 1)
        return CGFloat(count) * 56.0 + CGFloat(count - 1) * 2.5
    }

    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        max(minimumDrawerHeight(store: store), 240.0)
    }

    func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        store.scriptsEnabledActions.contains { store.isItemPinned(id: "scripts-\($0.id)") }
    }

    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        itemId.hasPrefix("scripts-")
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return store.scriptsEnabledActions.count
    }

    func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard isDecomposed(store: store), store.scriptsEnabledActions.indices.contains(index) else { return nil }
        return "scripts-\(store.scriptsEnabledActions[index].id)"
    }

    func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard isDecomposed(store: store), store.scriptsEnabledActions.indices.contains(index) else { return nil }
        return store.scriptsEnabledActions[index].name
    }
}

@MainActor
struct DefaultAICapabilityProvider: PurahPodCapabilityProvider {
    let podId: String = "ai"
    var isDecomposed: Bool { true }
    var decomposedPolicy: PurahDecomposedPolicy {
        PurahDecomposedPolicy(
            maxRailItems: 4,
            minChipHeight: 52.0,
            maxChipHeight: 210.0,
            spacing: 2.5,
            overflowStrategy: .truncate
        )
    }

    private func visibleSubItemIDs(store: PurahWorkspaceStore) -> [(id: String, title: String)] {
        let maxRoles = max(store.aiMaxRailRoles, 1)
        let roles = Array(store._aiRolePresets.filter(\.isEnabled).prefix(maxRoles)).map {
            (id: "ai-\($0.id)", title: $0.title)
        }
        let playbooks = store._aiPlaybooks.filter(\.pinToRail).map {
            (id: "ai-playbook-\($0.id)", title: $0.resolvedTitle)
        }
        return roles + playbooks
    }

    func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        let pinnedPlaybookCount = store._aiPlaybooks.filter(\.pinToRail).count
        let enabledCount = store._aiRolePresets.filter(\.isEnabled).count
        let count = min(enabledCount, max(store.aiMaxRailRoles, 1)) + pinnedPlaybookCount
        return PurahDecomposedPolicy(
            maxRailItems: max(count, 1),
            minChipHeight: 52.0,
            maxChipHeight: 210.0,
            spacing: 2.5,
            overflowStrategy: .truncate
        )
    }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: podId) { return false }
        return store._isAIDecomposed
    }

    func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        store._isAIDecomposed = decomposed
    }

    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        isDecomposed(store: store) ? 390.0 : 420.0
    }

    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 340.0, maximum: 560.0)
    }

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) {
            return 260.0
        }
        let count = visibleSubItemIDs(store: store).count
        let effectiveCount = max(count, 1)
        return CGFloat(effectiveCount) * 52.0 + CGFloat(effectiveCount - 1) * 2.5
    }

    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        320.0
    }

    func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        let enabledRoles = store._aiRolePresets.filter(\.isEnabled)
        if enabledRoles.contains(where: { store.isItemPinned(id: "ai-\($0.id)") }) {
            return true
        }
        return store._aiPlaybooks.filter(\.pinToRail).contains {
            store.isItemPinned(id: "ai-playbook-\($0.id)")
        }
    }

    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        itemId.hasPrefix("ai-")
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return visibleSubItemIDs(store: store).count
    }

    func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard isDecomposed(store: store) else { return nil }
        let items = visibleSubItemIDs(store: store)
        guard index >= 0, index < items.count else { return nil }
        return items[index].id
    }

    func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard isDecomposed(store: store) else { return nil }
        let items = visibleSubItemIDs(store: store)
        guard index >= 0, index < items.count else { return nil }
        return items[index].title
    }
}

@MainActor
struct DefaultCompositeCapabilityProvider: PurahPodCapabilityProvider {
    let podId: String
    let minHeight: CGFloat
    let adaptiveWidth: CGFloat?
    let preferredHeight: CGFloat?
    let widthBounds: PurahDrawerWidthBounds?

    var decomposedPolicy: PurahDecomposedPolicy {
        PurahDecomposedPolicy(maxRailItems: 1, minChipHeight: minHeight, maxChipHeight: 800.0, spacing: 0.0, overflowStrategy: .truncate)
    }

    init(
        podId: String,
        minHeight: CGFloat,
        adaptiveWidth: CGFloat? = nil,
        preferredHeight: CGFloat? = nil,
        widthBounds: PurahDrawerWidthBounds? = nil
    ) {
        self.podId = podId
        self.minHeight = minHeight
        self.adaptiveWidth = adaptiveWidth
        self.preferredHeight = preferredHeight
        self.widthBounds = widthBounds
    }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: podId) { return false }
        return false
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return 0
    }

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        minHeight
    }

    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        adaptiveWidth
    }

    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        widthBounds
    }

    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if let preferredHeight {
            return preferredHeight
        }
        return max(minHeight * 1.5, 240.0)
    }
}

@MainActor
struct DefaultClipboardCapabilityProvider: PurahPodCapabilityProvider {
    let podId: String = "clipboard"
    var decomposedPolicy: PurahDecomposedPolicy {
        PurahDecomposedPolicy(maxRailItems: 4, minChipHeight: 42.0, maxChipHeight: 185.0, spacing: 2.5, overflowStrategy: .smartFold)
    }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: podId) { return false }
        let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: store.userDefaults)
        return storage.bool(forKey: "isDecomposed")
    }

    func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: store.userDefaults)
        storage.set(decomposed, forKey: "isDecomposed")
    }

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 150.0 }
    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 380.0 }
    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 320.0, maximum: 520.0)
    }
    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 280.0 }
}
