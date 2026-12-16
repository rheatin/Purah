// Sources/PurahUI/Plugins/JSBackedPodPlugin.swift
import SwiftUI
import AppKit
import Observation
import PurahCore

/// A `PurahPodPlugin` backed by an isolated `JSPluginSandbox`.
///
/// Conforms directly to `PurahPodPlugin` so the rail strip, stepped container,
/// settings pages, and workspace store require zero special-case branching.
/// JavaScript evaluation runs strictly off `@MainActor` on the sandbox's
/// dedicated serial execution queue, delivering immutable parsed snapshots back
/// to `@MainActor`. Incrementing `renderRevision` triggers immediate SwiftUI
/// re-rendering of declarative drawers, stepped bodies, overviews, headers, and
/// rail bars.
@MainActor
@Observable
public final class JSBackedPodPlugin: PurahPodPlugin {
    public nonisolated let manifest: PurahPluginManifest
    public nonisolated let packageURL: URL

    @ObservationIgnored public let sandbox: JSPluginSandbox
    @ObservationIgnored public let diagnosticConsole: PluginDiagnosticConsole
    /// Optional injectable handler for host-mediated `purah.askAI(...)` calls
    /// (used by isolated tests; production routes through `PurahAIService.ask`).
    @ObservationIgnored public var aiAskHandler: (@MainActor (PurahABIAIRequest) async throws -> String)?
    /// Optional injectable HTTP fetcher for `purah.http.fetch(...)` so unit tests
    /// never touch the live network while still exercising full policy enforcement.
    @ObservationIgnored public var httpFetcher: PurahJSHTTPFetcher?
    /// Optional injectable URL opener for `purah.openURL(...)` and declarative `link`
    /// nodes (production uses `NSWorkspace.shared.open`).
    @ObservationIgnored public var urlOpener: (@MainActor (URL) -> Bool)?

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

    private struct SurfaceSnapshotKey: Hashable {
        let hook: String
        let extraArgsKey: String
        let renderRevision: UInt64
        let storageRevision: UInt64
        let errorRevision: UInt64
        let themeRevision: UInt64
        let isDark: Bool
        let isDecomposed: Bool
    }

    @ObservationIgnored private var railBarCache: (key: QueryCacheKey, value: PurahRailBarDescriptor)?
    @ObservationIgnored private var headerAccessoryCache: (key: QueryCacheKey, value: PurahHeaderAccessoryDescriptor?)?
    @ObservationIgnored private var headerTrailingCache: (key: QueryCacheKey, value: [PurahHeaderTrailingItem])?
    @ObservationIgnored private var steppedItemsCache: (key: QueryCacheKey, value: [PurahPluginSubItem])?
    @ObservationIgnored private var handoffTargetsCache: (revision: UInt64, value: [PurahHandoffTarget])?
    @ObservationIgnored private var surfaceSnapshotCache: [SurfaceSnapshotKey: PurahDeclarativeNode] = [:]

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

    private func makeSurfaceSnapshotKey(
        hook: String,
        extraArgs: [Any],
        context: PurahPluginContext
    ) -> SurfaceSnapshotKey {
        let extraKey = extraArgs.map { String(describing: $0) }.joined(separator: "\u{1F}")
        return SurfaceSnapshotKey(
            hook: hook,
            extraArgsKey: extraKey,
            renderRevision: renderRevision,
            storageRevision: sandbox.storageMutationRevision,
            errorRevision: sandbox.errorRevision,
            themeRevision: ThemeManager.shared.packStore.stateRevision,
            isDark: PurahABIContextPayload.resolvedIsDark(),
            isDecomposed: context.store.isPodDecomposed(context.pod.id)
        )
    }

    private func clearQueryCaches() {
        railBarCache = nil
        headerAccessoryCache = nil
        headerTrailingCache = nil
        steppedItemsCache = nil
        handoffTargetsCache = nil
        surfaceSnapshotCache.removeAll(keepingCapacity: true)
    }

    /// Observable revision bumped whenever JS state may have mutated.
    public private(set) var renderRevision: UInt64 = 0

    public var runtimeState: PurahJSPluginRuntimeState {
        sandbox.runtimeState
    }

    public init(
        manifest: PurahPluginManifest,
        packageURL: URL,
        sandbox: JSPluginSandbox,
        diagnosticConsole: PluginDiagnosticConsole? = nil
    ) {
        self.manifest = manifest
        self.packageURL = packageURL
        self.sandbox = sandbox
        self.diagnosticConsole = diagnosticConsole ?? sandbox.diagnosticConsole

        if sandbox.hasExport("decomposedPolicy"),
           let json = sandbox.callJSON("decomposedPolicy", contextPayload: PurahABIContextPayload.forLoadTime(pluginId: manifest.id)) {
            self.declaredDecomposedPolicy = PurahABIDecomposedPolicy.decode(json)
        } else {
            self.declaredDecomposedPolicy = nil
        }

        wireHostCallbacks()
    }

    public func bindStore(_ store: PurahWorkspaceStore) {
        boundStore = store
    }

    private func resolvedHook(primary: String, fallback: String) -> String? {
        if sandbox.hasExport(primary) { return primary }
        if sandbox.hasExport(fallback) { return fallback }
        return nil
    }

    private func resolvedHookAsync(primary: String, fallback: String) async -> String? {
        if await sandbox.hasExportAsync(primary) { return primary }
        if await sandbox.hasExportAsync(fallback) { return fallback }
        return nil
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
        sandbox.onAskAI = { [weak self] requestJSON in
            self?.handleAskAIRequest(requestJSON)
        }
        sandbox.onHTTPFetch = { [weak self] request in
            self?.handleHTTPFetchRequest(request)
        }
        sandbox.onOpenURL = { [weak self] url in
            self?.openExternalURL(url) ?? false
        }
        sandbox.onSetAlert = { [weak self] title, severity in
            self?.handleSetAlert(title: title, severity: severity)
        }
        sandbox.onClearAlert = { [weak self] in
            self?.handleClearAlert()
        }
    }

    private func handleAskAIRequest(_ requestJSON: String) {
        guard let data = requestJSON.data(using: .utf8),
              let request = try? JSONDecoder().decode(PurahABIAIRequest.self, from: data),
              !request.id.isEmpty else {
            return
        }
        // Host capability gate: a JS plugin must declare `"usesAI": true` in its manifest
        // before it is allowed to invoke Purah's AI Assistant.
        guard manifest.usesAI else {
            let errorMessage = "\(manifest.displayName) did not declare AI use in its manifest."
            diagnosticConsole.record(
                pluginId: manifest.id,
                level: .warning,
                source: "js.capability",
                message: errorMessage
            )
            Task { @MainActor [weak self] in
                await self?.sandbox.deliverAIResponseAsync(
                    requestId: request.id,
                    answer: nil,
                    error: errorMessage
                )
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let answer: String
                if let customHandler = self.aiAskHandler {
                    answer = try await customHandler(request)
                } else {
                    answer = try await PurahAIService.ask(
                        request.prompt,
                        system: request.system,
                        privacy: request.privacyMode
                    )
                }
                await self.sandbox.deliverAIResponseAsync(requestId: request.id, answer: answer, error: nil)
                self.bumpRenderRevision()
            } catch {
                await self.sandbox.deliverAIResponseAsync(
                    requestId: request.id,
                    answer: nil,
                    error: error.localizedDescription
                )
            }
        }
    }

    private func handleHTTPFetchRequest(_ request: PurahJSHTTPFetchBridgeRequest) {
        guard !request.id.isEmpty else { return }
        let allowedDomains = manifest.allowedDomains ?? sandbox.allowedDomains
        let activeFetcher = httpFetcher
        let timeoutSeconds = request.timeoutMs.map { $0 / 1000.0 }
        let pluginId = manifest.id
        let console = diagnosticConsole

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let response = try await PurahJSHTTPExecutor.execute(
                    rawURL: request.url,
                    method: request.method ?? "GET",
                    headers: request.headers ?? [:],
                    body: request.body,
                    timeoutSeconds: timeoutSeconds,
                    allowedDomains: allowedDomains,
                    fetcher: activeFetcher
                )
                await self?.deliverHTTPFetchOutcome(
                    requestId: request.id,
                    response: response,
                    error: nil
                )
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                let level: PluginDiagnosticLevel = (error is PurahJSCapabilityError) ? .warning : .error
                console.record(
                    pluginId: pluginId,
                    level: level,
                    source: "js.http",
                    message: message
                )
                await self?.deliverHTTPFetchOutcome(
                    requestId: request.id,
                    response: nil,
                    error: message
                )
            }
        }
    }

    private func deliverHTTPFetchOutcome(
        requestId: String,
        response: PurahJSHTTPResponse?,
        error: String?
    ) async {
        await sandbox.deliverHTTPResponseAsync(
            requestId: requestId,
            response: response,
            error: error
        )
        bumpRenderRevision()
    }

    @discardableResult
    public func openExternalURL(_ url: URL) -> Bool {
        let allowedSchemes = manifest.allowedURLSchemes ?? sandbox.allowedURLSchemes
        switch PurahJSCapabilityPolicy.validateOpenURL(
            url.absoluteString,
            allowedURLSchemes: allowedSchemes
        ) {
        case .success(let validated):
            if let urlOpener {
                return urlOpener(validated)
            }
            if PurahWorkspaceStore.isTestingEnvironment {
                return true
            }
            return NSWorkspace.shared.open(validated)
        case .failure(let error):
            let detail = "Blocked openURL: \(error.localizedDescription)"
            DiagnosticLogger.shared.warn("JSPlugin.\(manifest.id)", detail)
            diagnosticConsole.record(
                pluginId: manifest.id,
                level: .warning,
                source: "js.capability",
                message: detail
            )
            return false
        }
    }

    private func handleSetAlert(title: String, severity: PurahPluginAlertSeverity) {
        guard manifest.supportsAlerts, let store = boundStore else {
            return
        }
        store.setPluginAlert(id: manifest.id, title: title, severity: severity)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            store.deliverAlert(
                forPodId: manifest.id,
                id: manifest.id,
                message: trimmed,
                icon: manifest.systemIcon
            )
        }
    }

    private func handleClearAlert() {
        guard let store = boundStore else { return }
        store.clearPluginAlert(id: manifest.id)
        store.acknowledgeAllAlerts(forPodId: manifest.id)
    }

    public func acknowledgeAllAlerts(context: PurahPluginContext) {
        boundStore = context.store
        context.store.clearPluginAlert(id: manifest.id)
        context.store.acknowledgeAllAlerts(forPodId: manifest.id)
        if sandbox.hasExport("acknowledgeAllAlerts") {
            let payload = PurahABIContextPayload.from(context: context)
            sandbox.callVoid("acknowledgeAllAlerts", contextPayload: payload)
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

    public func performAction(
        _ actionId: String,
        value: String? = nil,
        context: PurahPluginContext
    ) {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context)
        sandbox.callVoid("onAction", extraArgs: [actionId], contextPayload: payload, actionValue: value)
        bumpRenderRevision()
        context.store.invalidateLayoutCache()
    }

    public func performActionAsync(
        _ actionId: String,
        value: String? = nil,
        context: PurahPluginContext
    ) async {
        boundStore = context.store
        let payload = PurahABIContextPayload.from(context: context)
        await sandbox.callVoidAsync("onAction", extraArgs: [actionId], contextPayload: payload, actionValue: value)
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

    // MARK: - Composite Drawer & Off-MainActor Snapshot Rendering

    fileprivate func evaluateAndCacheSurfaceSnapshot(
        hook: String,
        extraArgs: [Any],
        context: PurahPluginContext
    ) -> PurahDeclarativeNode? {
        let key = makeSurfaceSnapshotKey(hook: hook, extraArgs: extraArgs, context: context)
        if let cached = surfaceSnapshotCache[key] {
            return cached
        }
        let payload = PurahABIContextPayload.from(context: context)
        let node = sandbox.renderNode(hook, extraArgs: extraArgs, contextPayload: payload)
        if let node {
            surfaceSnapshotCache[key] = node
        }
        return node
    }

    /// Evaluates the requested declarative render hook (defaulting to
    /// `renderDrawer` / `render`) off `@MainActor`, decodes the JSON tree off
    /// `@MainActor`, caches the immutable snapshot, and returns it.
    public func renderNodeAsync(
        hook: String? = nil,
        extraArgs: [Any] = [],
        context: PurahPluginContext
    ) async -> PurahDeclarativeNode? {
        boundStore = context.store
        let resolved: String
        if let hook {
            resolved = hook
        } else {
            resolved = await resolvedHookAsync(primary: "renderDrawer", fallback: "render") ?? "renderDrawer"
        }
        let key = makeSurfaceSnapshotKey(hook: resolved, extraArgs: extraArgs, context: context)
        let payload = PurahABIContextPayload.from(context: context)
        let node = await sandbox.renderNodeAsync(resolved, extraArgs: extraArgs, contextPayload: payload)
        if let node {
            surfaceSnapshotCache[key] = node
        }
        return node
    }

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
                    return self.evaluateAndCacheSurfaceSnapshot(
                        hook: hook,
                        extraArgs: extraArgs,
                        context: context
                    )
                },
                onAction: { [weak self] actionId in
                    self?.performAction(actionId, context: context)
                },
                onValueAction: { [weak self] actionId, value in
                    self?.performAction(actionId, value: value, context: context)
                },
                onOpenURL: { [weak self] url in
                    _ = self?.openExternalURL(url)
                }
            )
        )
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        let hook = resolvedHook(primary: "renderDrawer", fallback: "render") ?? "renderDrawer"
        return makeSurfaceView(hook: hook, wrapsInScrollableBody: true, context: context)
    }

    // MARK: - Context Menu

    public func contextMenuActions(
        subItemId: String?,
        context: PurahPluginContext
    ) -> [PurahMenuAction] {
        _ = renderRevision
        boundStore = context.store
        guard let hook = resolvedHook(primary: "contextMenu", fallback: "contextMenuItems") else {
            return []
        }
        let payload = PurahABIContextPayload.from(context: context)
        let idArg: Any = subItemId ?? NSNull()
        guard let json = sandbox.callJSON(hook, extraArgs: [idArg], contextPayload: payload) else {
            return []
        }
        return buildContextMenuActions(from: json, subItemId: subItemId, context: context)
    }

    public func contextMenuActionsAsync(
        subItemId: String?,
        context: PurahPluginContext
    ) async -> [PurahMenuAction] {
        boundStore = context.store
        guard let hook = await resolvedHookAsync(primary: "contextMenu", fallback: "contextMenuItems") else {
            return []
        }
        let payload = PurahABIContextPayload.from(context: context)
        let idArg: Any = subItemId ?? NSNull()
        guard let json = await sandbox.callJSONAsync(hook, extraArgs: [idArg], contextPayload: payload) else {
            return []
        }
        return buildContextMenuActions(from: json, subItemId: subItemId, context: context)
    }

    private func buildContextMenuActions(
        from json: String,
        subItemId: String?,
        context: PurahPluginContext
    ) -> [PurahMenuAction] {
        let decoded = PurahABIMenuItem.decodeList(json)
        return decoded.compactMap { item in
            guard item.isSeparator != true, !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return PurahMenuAction(
                id: item.id,
                title: item.title,
                systemImage: item.systemImage,
                isDestructive: item.isDestructive ?? false
            ) { [weak self] in
                guard let self else { return }
                self.boundStore = context.store
                let payload = PurahABIContextPayload.from(context: context)
                if self.sandbox.hasExport("onContextMenuAction") {
                    let subArg: Any = subItemId ?? NSNull()
                    self.sandbox.callVoid(
                        "onContextMenuAction",
                        extraArgs: [item.id, subArg],
                        contextPayload: payload
                    )
                    self.bumpRenderRevision()
                    context.store.invalidateLayoutCache()
                } else {
                    self.performAction(item.id, context: context)
                }
            }
        }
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

    // MARK: - Settings & SecretStore Routing

    public func settingsSections(store: PurahWorkspaceStore) -> [PurahPluginSettingSection] {
        _ = renderRevision
        boundStore = store
        guard sandbox.hasExport("settingsSchema") else { return [] }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        guard let json = sandbox.callJSON("settingsSchema", contextPayload: payload) else { return [] }
        return PurahPluginSettingSection.decodeList(json)
    }

    private func isDeclaredSecretField(key: String, store: PurahWorkspaceStore) -> Bool {
        settingsSections(store: store).contains { section in
            section.items.contains { $0.id == key && $0.type == "secretField" }
        }
    }

    /// Writes a `secretField` value strictly through `SecretStore` (NEVER `UserDefaults`)
    /// and notifies the plugin without passing raw secret material into JS storage hooks.
    public func setSecretSetting(key: String, value: String?, store: PurahWorkspaceStore) {
        boundStore = store
        let scopedKey = JSPluginSandbox.secretStorageKey(pluginId: manifest.id, key: key)
        sandbox.secretStore.setSecret(value, forKey: scopedKey)
        let isConfigured = sandbox.secretStore.secret(forKey: scopedKey) != nil
        notifySecretChanged(key: key, isConfigured: isConfigured, store: store)
    }

    private func notifySecretChanged(key: String, isConfigured: Bool, store: PurahWorkspaceStore) {
        boundStore = store
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        if sandbox.hasExport("onSecretChanged") {
            sandbox.callVoid("onSecretChanged", extraArgs: [key, isConfigured], contextPayload: payload)
        }
        bumpRenderRevision()
        store.invalidateLayoutCache()
        store.onWindowsRebuildNeeded?()
    }

    public func onSettingChanged(key: String, value: String, store: PurahWorkspaceStore) {
        boundStore = store
        if isDeclaredSecretField(key: key, store: store) {
            setSecretSetting(key: key, value: value.isEmpty ? nil : value, store: store)
            return
        }
        guard let hook = resolvedHook(primary: "onSettingChanged", fallback: "onSettingsChanged") else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        sandbox.callVoid(hook, extraArgs: [key, value], contextPayload: payload)
        bumpRenderRevision()
        store.invalidateLayoutCache()
        store.onWindowsRebuildNeeded?()
    }

    public func onSettingChangedAsync(key: String, value: String, store: PurahWorkspaceStore) async {
        boundStore = store
        if isDeclaredSecretField(key: key, store: store) {
            let scopedKey = JSPluginSandbox.secretStorageKey(pluginId: manifest.id, key: key)
            sandbox.secretStore.setSecret(value.isEmpty ? nil : value, forKey: scopedKey)
            let isConfigured = sandbox.secretStore.secret(forKey: scopedKey) != nil
            let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
            if await sandbox.hasExportAsync("onSecretChanged") {
                await sandbox.callVoidAsync("onSecretChanged", extraArgs: [key, isConfigured], contextPayload: payload)
            }
            bumpRenderRevision()
            store.invalidateLayoutCache()
            store.onWindowsRebuildNeeded?()
            return
        }
        guard let hook = await resolvedHookAsync(primary: "onSettingChanged", fallback: "onSettingsChanged") else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        await sandbox.callVoidAsync(hook, extraArgs: [key, value], contextPayload: payload)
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
                pluginId: manifest.id,
                secretStore: sandbox.secretStore,
                sectionsProvider: { [weak self, weak store] in
                    guard let self, let store else { return [] }
                    return self.settingsSections(store: store)
                },
                onSettingChanged: { [weak self, weak store] key, val in
                    guard let self, let store else { return }
                    self.onSettingChanged(key: key, value: val, store: store)
                },
                onSecretChanged: { [weak self, weak store] key, isConfigured in
                    guard let self, let store else { return }
                    self.notifySecretChanged(key: key, isConfigured: isConfigured, store: store)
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
        guard resolvedHook(primary: "onPollingTick", fallback: "onTick") != nil,
              let interval = manifest.pollingInterval,
              interval > 0 else {
            return nil
        }
        return max(interval, PurahPluginManifest.minimumPollingInterval)
    }

    public func onPollingTick(store: PurahWorkspaceStore) async {
        boundStore = store
        guard let hook = await resolvedHookAsync(primary: "onPollingTick", fallback: "onTick") else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        await sandbox.callVoidAsync(hook, contextPayload: payload)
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

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        boundStore = store
        guard sandbox.hasExport("getAIContext") else { return nil }
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        guard let json = sandbox.callJSON("getAIContext", contextPayload: ctxPayload),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PurahAIContextContribution.self, from: data) else {
            return nil
        }
        let normalized = decoded.normalized(podId: manifest.id, displayTitle: manifest.displayName)
        return normalized.isEmpty ? nil : normalized
    }

    public func provideAIContextAsync(store: PurahWorkspaceStore) async -> PurahAIContextContribution? {
        boundStore = store
        guard await sandbox.hasExportAsync("getAIContext") else { return nil }
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        guard let json = await sandbox.callJSONAsync("getAIContext", contextPayload: ctxPayload),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PurahAIContextContribution.self, from: data) else {
            return nil
        }
        let normalized = decoded.normalized(podId: manifest.id, displayTitle: manifest.displayName)
        return normalized.isEmpty ? nil : normalized
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        guard sandbox.hasExport("getAIActions") else { return [] }
        let ctxPayload = PurahABIContextPayload.forLoadTime(pluginId: manifest.id)
        guard let json = sandbox.callJSON("getAIActions", contextPayload: ctxPayload),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([PurahAIActionDescriptor].self, from: data) else {
            return []
        }
        return decoded.map { $0.normalized(podId: manifest.id) }
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        boundStore = store
        guard sandbox.hasExport("executeAIAction") else {
            return .failure("Action '\(actionId)' is not supported by pod '\(manifest.id)'.")
        }
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        let raw = sandbox.callJSON(
            "executeAIAction",
            extraArgs: [actionId, parameters],
            contextPayload: ctxPayload
        )
        return finalizeAIActionResult(raw: raw, actionId: actionId, store: store)
    }

    public func executeAIActionAsync(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) async -> PurahAIActionExecutionResult {
        boundStore = store
        guard await sandbox.hasExportAsync("executeAIAction") else {
            return .failure("Action '\(actionId)' is not supported by pod '\(manifest.id)'.")
        }
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        let raw = await sandbox.callJSONAsync(
            "executeAIAction",
            extraArgs: [actionId, parameters],
            contextPayload: ctxPayload
        )
        return finalizeAIActionResult(raw: raw, actionId: actionId, store: store)
    }

    private func finalizeAIActionResult(
        raw: String?,
        actionId: String,
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        guard let raw else {
            if let err = sandbox.lastError {
                return .failure(err)
            }
            return .failure("Plugin '\(manifest.displayName)' returned no result for action '\(actionId)'.")
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let result: PurahAIActionExecutionResult
        if let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(PurahAIActionExecutionResult.self, from: data) {
            result = decoded
        } else if trimmed.lowercased() == "true" {
            result = .success("Executed \(actionId).")
        } else if trimmed.lowercased() == "false" {
            result = .failure("Action '\(actionId)' failed.")
        } else {
            result = .success(trimmed)
        }

        if result.succeeded {
            bumpRenderRevision()
            store.invalidateLayoutCache()
        }
        return result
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
    let onValueAction: (String, String) -> Void
    let onOpenURL: (URL) -> Void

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
            pluginDirectoryURL: plugin.packageURL,
            allowedURLSchemes: plugin.manifest.allowedURLSchemes ?? [],
            onAction: onAction,
            onValueAction: onValueAction,
            onOpenURL: onOpenURL,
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
