// Sources/PurahUI/Plugins/JSBackedPodPlugin.swift
import SwiftUI
import Observation
import PurahCore

/// A `PurahPodPlugin` backed by an isolated `JSPluginSandbox`.
///
/// Conforms directly to `PurahPodPlugin` so the rail strip, stepped container,
/// settings pages, and workspace store require zero special-case branching.
/// Incrementing `renderRevision` triggers immediate SwiftUI re-rendering of
/// declarative drawers, stepped bodies, overviews, headers, and rail bars.
@MainActor
@Observable
public final class JSBackedPodPlugin: PurahPodPlugin {
    public nonisolated let manifest: PurahPluginManifest
    public nonisolated let packageURL: URL

    @ObservationIgnored public let sandbox: JSPluginSandbox
    @ObservationIgnored private let declaredDecomposedPolicy: PurahDecomposedPolicy?
    @ObservationIgnored private var cachedSteppedItems: [PurahPluginSubItem] = []
    @ObservationIgnored private weak var boundStore: PurahWorkspaceStore?

    private struct QueryCacheKey: Equatable {
        let renderRevision: UInt64
        let storageRevision: UInt64
        let errorRevision: UInt64
        let themeRevision: UInt64
        let appearanceMode: AppAppearanceMode
        let isDark: Bool
        let forceMonochromePods: Bool
        let edge: MountEdge
        let railWidth: CGFloat
        let slotHeight: CGFloat
        let drawerWidth: CGFloat
        let isExpanded: Bool
        let isPinned: Bool
        let isDecomposed: Bool
        let accentColor: Color
        let paletteStyle: AppThemeStyle
        let palettePrimaryAccent: Color
        let paletteBorderColor: Color
        let visibleSubItemIds: Set<String>
        let grantedPermissions: [String]
    }

    @ObservationIgnored private var railBarCache: (key: QueryCacheKey, value: PurahRailBarDescriptor)?
    @ObservationIgnored private var headerAccessoryCache: (key: QueryCacheKey, value: PurahHeaderAccessoryDescriptor?)?
    @ObservationIgnored private var headerTrailingCache: (key: QueryCacheKey, value: [PurahHeaderTrailingItem])?
    @ObservationIgnored private var steppedItemsCache: (key: QueryCacheKey, value: [PurahPluginSubItem])?
    @ObservationIgnored private var handoffTargetsCache: (revision: UInt64, value: [PurahHandoffTarget])?

    private func makeQueryCacheKey(context: PurahPluginContext) -> QueryCacheKey {
        let theme = ThemeManager.shared
        let grantedPermissions: [String]
        if manifest.permissions.isEmpty {
            grantedPermissions = []
        } else {
            grantedPermissions = manifest.permissions
                .filter { PermissionManager.shared.status(for: $0).isGranted }
                .map(\.rawValue)
        }
        return QueryCacheKey(
            renderRevision: renderRevision,
            storageRevision: sandbox.storageMutationRevision,
            errorRevision: sandbox.errorRevision,
            themeRevision: theme.packStore.stateRevision,
            appearanceMode: theme.appearanceMode,
            isDark: PurahABIContextPayload.resolvedIsDark(),
            forceMonochromePods: theme.forceMonochromePods,
            edge: context.edge,
            railWidth: context.railWidth,
            slotHeight: context.slotHeight,
            drawerWidth: context.drawerWidth,
            isExpanded: context.isExpanded,
            isPinned: context.isPinned,
            isDecomposed: context.store.isPodDecomposed(context.pod.id),
            accentColor: context.accentColor,
            paletteStyle: context.palette.style,
            palettePrimaryAccent: context.palette.primaryAccent,
            paletteBorderColor: context.palette.borderColor,
            visibleSubItemIds: context.visibleSubItemIds,
            grantedPermissions: grantedPermissions
        )
    }

    private func clearQueryCaches() {
        railBarCache = nil
        headerAccessoryCache = nil
        headerTrailingCache = nil
        steppedItemsCache = nil
        handoffTargetsCache = nil
    }

    /// Observable revision bumped whenever JS state may have mutated.
    public private(set) var renderRevision: UInt64 = 0

    public var runtimeState: PurahJSPluginRuntimeState {
        sandbox.runtimeState
    }

    public init(
        manifest: PurahPluginManifest,
        packageURL: URL,
        sandbox: JSPluginSandbox
    ) {
        self.manifest = manifest
        self.packageURL = packageURL
        self.sandbox = sandbox

        if sandbox.hasExport("decomposedPolicy"),
           let json = sandbox.callJSON("decomposedPolicy", contextPayload: PurahABIContextPayload.forLoadTime(pluginId: manifest.id)) {
            self.declaredDecomposedPolicy = PurahABIDecomposedPolicy.decode(json)
        } else {
            self.declaredDecomposedPolicy = nil
        }

        wireHostCallbacks()
    }

    private func wireHostCallbacks() {
        let pluginId = manifest.id
        sandbox.onToast = { [weak self] message in
            self?.boundStore?.onToast?(message, "sparkles")
        }
        sandbox.onWarning = { [weak self] message in
            self?.boundStore?.onCapacityWarningToast?(message)
        }
        sandbox.onHaptic = { [weak self] haptic in
            if let store = self?.boundStore {
                store.triggerControlHaptic(haptic)
            } else {
                SensoryFeedbackService.shared.performControlHapticIfEnabled(haptic)
            }
        }
        sandbox.onRefresh = { [weak self] in
            guard let self else { return }
            self.bumpRenderRevision()
            self.boundStore?.invalidateLayoutCache()
        }
        sandbox.onOpenSettings = { [weak self] in
            self?.boundStore?.openPluginSettings(id: pluginId)
        }
        sandbox.onDismiss = { [weak self] in
            guard let store = self?.boundStore else { return }
            if !store.isItemPinned(id: pluginId) {
                if store.activeDrawerItemId == pluginId { store.activeDrawerItemId = nil }
                if store.activeDrawerPodId == pluginId { store.activeDrawerPodId = nil }
                if store.activePodId == pluginId { store.activePodId = nil }
                if store.hoveredPodId == pluginId { store.hoveredPodId = nil }
                store.invalidateLayoutCache()
            }
        }
        sandbox.onHandoffSend = { [weak self] envelopeJSON in
            guard let self,
                  let store = self.boundStore,
                  let data = envelopeJSON.data(using: .utf8),
                  let envelope = try? JSONDecoder().decode(PurahHandoffSendEnvelope.self, from: data) else {
                return false
            }
            return PurahHandoffRouter.deliver(
                envelope.payload,
                from: pluginId,
                toPluginId: envelope.targetPluginId,
                targetId: envelope.targetId,
                isUserInitiated: false,
                store: store
            )
        }
    }

    public func bumpRenderRevision() {
        renderRevision &+= 1
        clearQueryCaches()
    }

    public func invalidate() {
        clearQueryCaches()
        sandbox.invalidate()
        boundStore = nil
    }

    // MARK: - Declarative Action Dispatch

    public func performAction(_ actionId: String, context: PurahPluginContext) {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context)
        sandbox.callVoid("onAction", extraArgs: [actionId], contextPayload: payload)
        bumpRenderRevision()
        context.store.invalidateLayoutCache()
    }

    public func retryAfterError() {
        sandbox.clearError()
        bumpRenderRevision()
    }

    // MARK: - Rail Bar

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        _ = renderRevision
        boundStore = context.store
        let cacheKey = makeQueryCacheKey(context: context)
        if let cached = railBarCache, cached.key == cacheKey {
            return cached.value
        }
        let defaultColor = dynamicBarColor(context: context) ?? context.accentColor
        guard sandbox.hasExport("railBarState") else {
            let desc = PurahRailBarDescriptor.solid(color: defaultColor, hasContent: true)
            railBarCache = (cacheKey, desc)
            return desc
        }
        let payload = PurahABIContextPayload.from(context: context)
        guard let json = sandbox.callJSON("railBarState", contextPayload: payload),
              let state = PurahABIRailBarState.decode(json) else {
            let desc = PurahRailBarDescriptor.solid(color: defaultColor, hasContent: true)
            railBarCache = (cacheKey, desc)
            return desc
        }

        let desc = state.toDescriptor(defaultColor: defaultColor, pluginId: manifest.id)
        railBarCache = (cacheKey, desc)
        return desc
    }

    // MARK: - Composite Drawer

    private func makeSurfaceView(
        hook: String,
        extraArgs: [Any] = [],
        wrapsInScrollableBody: Bool,
        context: PurahPluginContext
    ) -> AnyView {
        boundStore = context.store
        return AnyView(
            JSDeclarativeSurfaceView(
                plugin: self,
                store: context.store,
                wrapsInScrollableBody: wrapsInScrollableBody,
                renderNode: { [weak self] in
                    guard let self else { return nil }
                    let payload = PurahABIContextPayload.from(context: context)
                    return self.sandbox.renderNode(hook, extraArgs: extraArgs, contextPayload: payload)
                },
                onAction: { [weak self] actionId in
                    self?.performAction(actionId, context: context)
                }
            )
        )
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        makeSurfaceView(hook: "renderDrawer", wrapsInScrollableBody: true, context: context)
    }

    // MARK: - Header Accessory & Trailing Tools

    public func headerAccessory(context: PurahPluginContext) -> PurahHeaderAccessoryDescriptor? {
        _ = renderRevision
        boundStore = context.store
        let cacheKey = makeQueryCacheKey(context: context)
        if let cached = headerAccessoryCache, cached.key == cacheKey {
            return cached.value
        }
        guard sandbox.hasExport("headerAccessory") else {
            headerAccessoryCache = (cacheKey, nil)
            return nil
        }
        let payload = PurahABIContextPayload.from(context: context)
        let decoded = sandbox.callJSON("headerAccessory", contextPayload: payload)
            .flatMap { PurahHeaderAccessoryDescriptor.decode($0) }
        headerAccessoryCache = (cacheKey, decoded)
        return decoded
    }

    public func headerTrailingItems(context: PurahPluginContext) -> [PurahHeaderTrailingItem] {
        _ = renderRevision
        boundStore = context.store
        let cacheKey = makeQueryCacheKey(context: context)
        if let cached = headerTrailingCache, cached.key == cacheKey {
            return cached.value
        }
        guard sandbox.hasExport("headerTrailingItems") else {
            headerTrailingCache = (cacheKey, [])
            return []
        }
        let payload = PurahABIContextPayload.from(context: context)
        let decoded = sandbox.callJSON("headerTrailingItems", contextPayload: payload)
            .map { PurahHeaderTrailingItem.decodeList($0) } ?? []
        headerTrailingCache = (cacheKey, decoded)
        return decoded
    }

    public func onHeaderAction(actionId: String, context: PurahPluginContext) {
        boundStore = context.store
        guard sandbox.hasExport("onHeaderAction") else { return }
        let payload = PurahABIContextPayload.from(context: context)
        sandbox.callVoid("onHeaderAction", extraArgs: [actionId], contextPayload: payload)
        bumpRenderRevision()
        context.store.invalidateLayoutCache()
    }

    // MARK: - Stepped Mode & Overview

    public var supportedDrawerModes: Set<PurahDrawerMode> {
        sandbox.hasExport("steppedItems") ? [.composite, .stepped] : [.composite]
    }

    public var decomposedPolicy: PurahDecomposedPolicy {
        declaredDecomposedPolicy ?? (sandbox.hasExport("steppedItems") ? .calendarDefault : .standardComposite)
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        guard sandbox.hasExport("steppedItems") else { return false }
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return store.externalPodDecomposed(manifest.id) ?? manifest.defaultDecomposed ?? false
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        store.setExternalPodDecomposed(manifest.id, decomposed)
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        _ = renderRevision
        boundStore = context.store
        let cacheKey = makeQueryCacheKey(context: context)
        if let cached = steppedItemsCache, cached.key == cacheKey {
            return cached.value
        }
        guard sandbox.hasExport("steppedItems") else {
            steppedItemsCache = (cacheKey, [])
            return []
        }
        let payload = PurahABIContextPayload.from(context: context)
        guard let json = sandbox.callJSON("steppedItems", contextPayload: payload) else {
            steppedItemsCache = (cacheKey, [])
            return []
        }
        let items = PurahABISubItem.decodeList(json)
        cachedSteppedItems = items
        steppedItemsCache = (cacheKey, items)
        return items
    }

    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        _ = renderRevision
        return cachedSteppedItems.count
    }

    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard cachedSteppedItems.indices.contains(index) else { return nil }
        return cachedSteppedItems[index].id
    }

    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        cachedSteppedItems.contains { store.isItemPinned(id: $0.id) }
    }

    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        cachedSteppedItems.contains { $0.id == itemId }
    }

    public func steppedDrawerMinimumBodyHeight(subItemId: String) -> CGFloat {
        sandbox.hasExport("renderSteppedBody") ? 48.0 : .infinity
    }

    public func steppedDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        guard sandbox.hasExport("renderSteppedRowAccessory") else { return nil }
        return max(280.0, CGFloat(manifest.defaultDrawerWidth))
    }

    public func makeSteppedDrawerContent(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId) else { return nil }
        guard ownsSubItemId(subItemId, store: context.store) else { return nil }
        guard sandbox.hasExport("renderSteppedBody") else { return AnyView(EmptyView()) }
        return makeSurfaceView(hook: "renderSteppedBody", extraArgs: [subItemId], wrapsInScrollableBody: true, context: context)
    }

    public func makeSteppedRowAccessory(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId),
              sandbox.hasExport("renderSteppedRowAccessory"),
              ownsSubItemId(subItemId, store: context.store) else { return nil }
        return makeSurfaceView(hook: "renderSteppedRowAccessory", extraArgs: [subItemId], wrapsInScrollableBody: false, context: context)
    }

    public func makeOverviewDrawerContent(context: PurahPluginContext) -> AnyView? {
        guard sandbox.hasExport("renderOverview") else { return nil }
        return makeSurfaceView(hook: "renderOverview", wrapsInScrollableBody: true, context: context)
    }

    // MARK: - Settings

    public func settingsSections(store: PurahWorkspaceStore) -> [PurahPluginSettingSection] {
        _ = renderRevision
        boundStore = store
        guard sandbox.hasExport("settingsSchema") else { return [] }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        guard let json = sandbox.callJSON("settingsSchema", contextPayload: payload) else { return [] }
        return PurahPluginSettingSection.decodeList(json)
    }

    public func onSettingChanged(key: String, value: String, store: PurahWorkspaceStore) {
        boundStore = store
        guard sandbox.hasExport("onSettingChanged") else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        sandbox.callVoid("onSettingChanged", extraArgs: [key, value], contextPayload: payload)
        bumpRenderRevision()
        store.invalidateLayoutCache()
        store.onWindowsRebuildNeeded?()
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        boundStore = store
        guard sandbox.hasExport("settingsSchema") else { return nil }
        return AnyView(
            PurahDeclarativeSettingsView(
                store: store,
                sectionsProvider: { [weak self, weak store] in
                    guard let self, let store else { return [] }
                    return self.settingsSections(store: store)
                },
                onSettingChanged: { [weak self, weak store] key, val in
                    guard let self, let store else { return }
                    self.onSettingChanged(key: key, value: val, store: store)
                }
            )
        )
    }

    // MARK: - Rail Tap, Lifecycle, Polling & Dimensions

    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        boundStore = context.store
        if sandbox.hasExport("onRailTap") {
            let payload = PurahABIContextPayload.from(context: context)
            let idArg: Any = subItemId ?? NSNull()
            let handled = sandbox.callBool("onRailTap", extraArgs: [idArg], contextPayload: payload)
            bumpRenderRevision()
            if handled { return }
        }
        context.performHaptic(.levelChange)
        context.requestExpand()
    }

    public func onMount(store: PurahWorkspaceStore) {
        boundStore = store
        sandbox.callVoid("onMount")
        if sandbox.hasExport("steppedItems") {
            let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
            if let json = sandbox.callJSON("steppedItems", contextPayload: payload) {
                cachedSteppedItems = PurahABISubItem.decodeList(json)
            }
        }
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        sandbox.callVoid("onUnmount")
    }

    public var preferredPollingInterval: TimeInterval? {
        guard sandbox.hasExport("onPollingTick"), let interval = manifest.pollingInterval, interval > 0 else {
            return nil
        }
        return max(interval, PurahPluginManifest.minimumPollingInterval)
    }

    public func onPollingTick(store: PurahWorkspaceStore) async {
        boundStore = store
        guard sandbox.hasExport("onPollingTick") else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        sandbox.callVoid("onPollingTick", contextPayload: payload)
        bumpRenderRevision()
    }

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        CGFloat(manifest.defaultDrawerWidth)
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds.resolve(
            declaredMinimum: manifest.minimumDrawerWidth.map { CGFloat($0) },
            declaredMaximum: manifest.maximumDrawerWidth.map { CGFloat($0) },
            defaultWidth: CGFloat(manifest.defaultDrawerWidth)
        )
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        guard !isDecomposed(store: store) else {
            return decomposedPolicy(store: store)
                .calculateMinimumHeight(activeCount: subItemCount(store: store))
        }
        let declared = manifest.minimumDrawerHeight.map { CGFloat($0) }
        return max(declared ?? 120.0, 120.0)
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        let floor = minimumDrawerHeight(store: store)
        guard !isDecomposed(store: store) else {
            return max(floor, floor * 1.5)
        }
        let declared = manifest.preferredDrawerHeight.map { CGFloat($0) }
        return max(declared ?? (floor * 1.5), floor + 24.0)
    }

    // MARK: - Dynamic Colors

    public var usesAdaptiveTelemetryColor: Bool {
        sandbox.hasExport("dynamicBarColorHex")
    }

    public func dynamicBarColor(context: PurahPluginContext) -> Color? {
        _ = renderRevision
        guard sandbox.hasExport("dynamicBarColorHex") else { return nil }
        let payload = PurahABIContextPayload.from(context: context)
        return sandbox.callString("dynamicBarColorHex", contextPayload: payload).map { Color(hex: $0) }
    }

    public func dynamicAccentColor(store: PurahWorkspaceStore?) -> Color? {
        _ = renderRevision
        guard sandbox.hasExport("dynamicAccentColorHex"), let store else { return nil }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        return sandbox.callString("dynamicAccentColorHex", contextPayload: payload).map { Color(hex: $0) }
    }

    // MARK: - Cross-Pod Handoff

    public var handoffTargets: [PurahHandoffTarget] {
        if let cached = handoffTargetsCache, cached.revision == renderRevision {
            return cached.value
        }
        let resolved: [PurahHandoffTarget]
        if sandbox.hasExport("handoffTargets") {
            let ctx = PurahABIContextPayload.forLoadTime(pluginId: manifest.id)
            if let json = sandbox.callJSON("handoffTargets", contextPayload: ctx),
               let data = json.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([PurahHandoffTarget].self, from: data) {
                resolved = decoded
            } else {
                resolved = manifest.handoffTargets ?? []
            }
        } else {
            resolved = manifest.handoffTargets ?? []
        }
        handoffTargetsCache = (renderRevision, resolved)
        return resolved
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        boundStore = context.store
        guard sandbox.hasExport("onReceiveHandoff") else { return false }
        guard let payloadData = try? JSONEncoder().encode(payload),
              let payloadObject = try? JSONSerialization.jsonObject(with: payloadData) else {
            return false
        }
        let ctxPayload = PurahABIContextPayload.from(context: context)
        let accepted = sandbox.callBool(
            "onReceiveHandoff",
            extraArgs: [targetId, payloadObject],
            contextPayload: ctxPayload
        )
        if accepted {
            bumpRenderRevision()
            context.store.invalidateLayoutCache()
        }
        return accepted
    }
}

/// Subscribes SwiftUI to `JSBackedPodPlugin.renderRevision` and `ThemeManager.shared`
/// so JS state changes and theme pack switches both immediately re-render the tree.
/// Drawer, stepped body, and `+N more` overview surfaces opt into `PurahScrollableBody`
/// so tall declarative trees scroll smoothly without clipping or stealing focus.
@MainActor
private struct JSDeclarativeSurfaceView: View {
    let plugin: JSBackedPodPlugin
    let store: PurahWorkspaceStore
    let wrapsInScrollableBody: Bool
    let renderNode: () -> PurahDeclarativeNode?
    let onAction: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var resolvedAccentOverride: Color? {
        guard !ThemeManager.shared.forceMonochromePods else { return nil }
        if let customHex = store.customPodColors[plugin.manifest.id], !customHex.isEmpty {
            return Color(hex: customHex)
        }
        return plugin.dynamicAccentColor(store: store)
    }

    var body: some View {
        let _ = plugin.renderRevision
        let _ = ThemeManager.shared.activeThemePackId
        let _ = ThemeManager.shared.packStore.stateRevision
        let _ = ThemeManager.shared.appearanceMode
        let _ = ThemeManager.shared.forceMonochromePods
        let _ = colorScheme

        let initialState = plugin.runtimeState
        let node: PurahDeclarativeNode? = (initialState == .ready) ? renderNode() : nil
        let finalState = plugin.runtimeState
        let rendered = PurahDeclarativeViewRenderer(
            node: node,
            runtimeState: finalState,
            accentColor: resolvedAccentOverride,
            onAction: onAction,
            onRetry: plugin.sandbox.didFailInitialLoad ? nil : { [weak plugin] in
                plugin?.retryAfterError()
            }
        )

        if wrapsInScrollableBody {
            PurahScrollableBody(
                .vertical,
                indicators: .hidden,
                contentInsets: EdgeInsets(top: 1, leading: 2, bottom: 4, trailing: 2)
            ) {
                rendered
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            rendered
        }
    }
}
