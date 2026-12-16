// Sources/PurahUI/Plugins/PurahHandoffRouter.swift
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PurahCore

/// Resolved cross-pod handoff destination for a currently enabled plugin.
public struct PurahResolvedHandoffDestination: Identifiable, Equatable, Sendable {
    public let pluginId: String
    public let pluginDisplayName: String
    public let pluginSystemIcon: String
    public let target: PurahHandoffTarget

    public var id: String { "\(pluginId)::\(target.id)" }

    public init(
        pluginId: String,
        pluginDisplayName: String,
        pluginSystemIcon: String,
        target: PurahHandoffTarget
    ) {
        self.pluginId = pluginId
        self.pluginDisplayName = pluginDisplayName
        self.pluginSystemIcon = pluginSystemIcon
        self.target = target
    }
}

/// Short, scannable intent badge shown next to a rail bar ONLY while dragging
/// compatible content over it.
public struct PurahRailDragIntentBadge: Equatable, Sendable {
    public let title: String
    public let systemImage: String

    public init(title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }
}

/// Host router for cross-pod data handoff across built-in Swift pods, C-ABI `.dylib`
/// plugins, and sandboxed JavaScript plugins.
///
/// Enforces Purah's clean-drawer and trust invariants:
/// - Only enabled, mounted plugins appear as destinations.
/// - The sending plugin is excluded from its own destination list.
/// - Every payload passes through `PurahHandoffPayload.validated()` before delivery.
@MainActor
public enum PurahHandoffRouter {
    private static var lastHapticAt: Date = .distantPast
    private static let minimumHapticInterval: TimeInterval = 0.25

    /// Returns every enabled pod target that accepts `kind`, preserving rail pod order.
    public static func availableDestinations(
        for kind: PurahHandoffKind,
        excluding sourcePluginId: String? = nil,
        store: PurahWorkspaceStore,
        registry: PluginRegistry = .shared
    ) -> [PurahResolvedHandoffDestination] {
        var results: [PurahResolvedHandoffDestination] = []
        for pod in store.pods where pod.isEnabled {
            if let sourcePluginId, pod.id == sourcePluginId {
                continue
            }
            guard let plugin = registry.plugin(for: pod.id) else { continue }
            for target in plugin.handoffTargets where target.accepts(kind) {
                results.append(
                    PurahResolvedHandoffDestination(
                        pluginId: pod.id,
                        pluginDisplayName: plugin.manifest.displayName,
                        pluginSystemIcon: plugin.manifest.systemIcon,
                        target: target
                    )
                )
            }
        }
        return results
    }

    /// Validates and delivers a handoff payload to a specific enabled plugin target.
    @discardableResult
    public static func deliver(
        _ rawPayload: PurahHandoffPayload,
        from stampedSourcePluginId: String? = nil,
        toPluginId targetPluginId: String,
        targetId: String? = nil,
        isUserInitiated: Bool = true,
        store: PurahWorkspaceStore,
        registry: PluginRegistry = .shared
    ) -> Bool {
        let candidate = stampedSourcePluginId.map { rawPayload.withSourcePluginId($0) } ?? rawPayload
        guard let payload = candidate.validated() else {
            DiagnosticLogger.shared.warn("Handoff", "Rejected invalid handoff payload of kind '\(rawPayload.kind.rawValue)'.")
            return false
        }
        guard let pod = store.pods.first(where: { $0.id == targetPluginId && $0.isEnabled }),
              let plugin = registry.plugin(for: targetPluginId) else {
            DiagnosticLogger.shared.warn("Handoff", "Ignored handoff to disabled or missing pod '\(targetPluginId)'.")
            return false
        }

        let targets = plugin.handoffTargets
        let resolvedTarget: PurahHandoffTarget?
        if let targetId, !targetId.isEmpty {
            resolvedTarget = targets.first { $0.id == targetId && $0.accepts(payload.kind) }
        } else {
            resolvedTarget = targets.first { $0.accepts(payload.kind) }
        }
        guard let target = resolvedTarget else {
            DiagnosticLogger.shared.warn("Handoff", "Pod '\(targetPluginId)' has no handoff target accepting '\(payload.kind.rawValue)'.")
            return false
        }

        let context = makeContext(
            for: pod,
            plugin: plugin,
            store: store,
            willExpand: target.autoExpandDrawer
        )
        let accepted = plugin.receiveHandoff(payload, targetId: target.id, context: context)
        if accepted {
            if target.autoExpandDrawer {
                let targetItemId: String?
                if plugin.isDecomposed(store: store),
                   plugin.subItemCount(store: store) > 0,
                   let firstChipId = plugin.steppedItems(context: context).first?.id {
                    targetItemId = firstChipId
                } else {
                    targetItemId = nil
                }
                store.activateDrawerForHandoff(podId: targetPluginId, itemId: targetItemId)
            }
            if isUserInitiated {
                let now = Date()
                if now.timeIntervalSince(lastHapticAt) >= minimumHapticInterval {
                    lastHapticAt = now
                    store.triggerControlHaptic(.alignment)
                }
                store.invalidateLayoutCache()
            }
        }
        return accepted
    }

    /// Builds a single compact `Send to… >` context-menu submenu entry for `payload`.
    /// Returns `nil` when no other enabled pod accepts this payload kind.
    public static func sendToSubmenuEntry(
        for payload: PurahHandoffPayload,
        title: String = "handoff.send_to".localized,
        store: PurahWorkspaceStore,
        registry: PluginRegistry = .shared
    ) -> PurahDropdownEntry? {
        guard payload.validated() != nil else { return nil }
        let destinations = availableDestinations(
            for: payload.kind,
            excluding: payload.sourcePluginId,
            store: store,
            registry: registry
        )
        guard !destinations.isEmpty else { return nil }

        let children: [PurahDropdownEntry] = destinations.map { dest in
            .item(
                PurahDropdownItem(
                    id: "handoff-dest-\(dest.id)",
                    title: dest.target.title,
                    systemImage: dest.target.systemImage,
                    showsCheckmark: false
                ) {
                    _ = deliver(
                        payload,
                        toPluginId: dest.pluginId,
                        targetId: dest.target.id,
                        store: store,
                        registry: registry
                    )
                }
            )
        }

        return .item(
            PurahDropdownItem(
                id: "handoff-send-to",
                title: title,
                systemImage: "paperplane",
                showsCheckmark: false,
                children: children
            )
        )
    }

    // MARK: - Edge Rail Drop Bridging

    /// Resolves the concise drag-over intent badge for a rail bar when dragging
    /// content over `plugin`. Returns `nil` when the pod accepts no drops.
    public static func dragIntentBadge(for plugin: any PurahPodPlugin) -> PurahRailDragIntentBadge? {
        let targets = plugin.handoffTargets
        guard !targets.isEmpty || !plugin.supportedDropTypes.isEmpty else { return nil }

        switch plugin.manifest.id {
        case "ai":
            return PurahRailDragIntentBadge(
                title: "handoff.target.ask_ai".localized,
                systemImage: "sparkles"
            )
        case "notes":
            return PurahRailDragIntentBadge(
                title: "handoff.target.new_note".localized,
                systemImage: "note.text.badge.plus"
            )
        case "clipboard":
            return PurahRailDragIntentBadge(
                title: "handoff.badge.copy".localized,
                systemImage: "doc.on.clipboard"
            )
        case "scripts":
            return PurahRailDragIntentBadge(
                title: "handoff.badge.save_script".localized,
                systemImage: "terminal"
            )
        case "terminal":
            return PurahRailDragIntentBadge(
                title: "handoff.badge.run".localized,
                systemImage: "apple.terminal"
            )
        case "todo", "todos":
            return PurahRailDragIntentBadge(
                title: "handoff.target.new_todo".localized,
                systemImage: "checkmark.circle"
            )
        case "shelf", "dropshelf":
            return PurahRailDragIntentBadge(
                title: "handoff.badge.stash".localized,
                systemImage: "tray.and.arrow.down"
            )
        default:
            if let first = targets.first {
                return PurahRailDragIntentBadge(title: first.title, systemImage: first.systemImage)
            }
            return PurahRailDragIntentBadge(
                title: plugin.manifest.displayName,
                systemImage: plugin.manifest.systemIcon
            )
        }
    }

    /// Maps declared `PurahHandoffTarget` accepted kinds to AppKit/SwiftUI `UTType`s
    /// so any built-in or external plugin automatically supports edge rail-bar drops.
    public static func supportedDropTypes(for targets: [PurahHandoffTarget]) -> [UTType] {
        guard !targets.isEmpty else { return [] }
        let kinds = Set(targets.flatMap(\.acceptedKinds))
        var types: [UTType] = []
        if kinds.contains(.file) || kinds.contains(.image) {
            types.append(.fileURL)
        }
        if kinds.contains(.image) {
            types.append(.image)
        }
        if kinds.contains(.url) {
            types.append(.url)
        }
        if kinds.contains(.text) || kinds.contains(.color) {
            types.append(.plainText)
            types.append(.utf8PlainText)
        }
        return types
    }

    /// Ingests an edge rail-bar drag-and-drop operation and delivers the resolved
    /// `PurahHandoffPayload` to `plugin` through `deliver(...)`.
    public static func handleRailDrop(
        providers: [NSItemProvider],
        into plugin: any PurahPodPlugin,
        context: PurahPluginContext,
        registry: PluginRegistry = .shared
    ) -> Bool {
        let targets = plugin.handoffTargets
        guard !targets.isEmpty, !providers.isEmpty else { return false }
        let acceptedKinds = Set(targets.flatMap(\.acceptedKinds))
        let targetPluginId = plugin.manifest.id
        let store = context.store

        // 1. File URLs (highest fidelity for files and image files on disk)
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if !fileProviders.isEmpty, (acceptedKinds.contains(.file) || acceptedKinds.contains(.image)) {
            let group = DispatchGroup()
            let collector = LockedPathCollector()
            for provider in fileProviders {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    if let data = item as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil),
                       url.isFileURL {
                        collector.append(url.path)
                    } else if let url = item as? URL, url.isFileURL {
                        collector.append(url.path)
                    } else if let raw = item as? String,
                              let url = URL(string: raw),
                              url.isFileURL {
                        collector.append(url.path)
                    }
                }
            }
            group.notify(queue: .main) {
                let paths = collector.snapshot()
                guard !paths.isEmpty else { return }
                let allImages = paths.allSatisfy { path in
                    PurahHandoffPayload.imageFileExtensions.contains(
                        URL(fileURLWithPath: path).pathExtension.lowercased()
                    )
                }
                let kind: PurahHandoffKind = (allImages && acceptedKinds.contains(.image)) ? .image : .file
                let payload = PurahHandoffPayload.files(paths, kind: kind)
                _ = deliver(payload, toPluginId: targetPluginId, store: store, registry: registry)
            }
            return true
        }

        // 2. In-memory image bitmap data (browser images, screenshots without a disk file URL)
        if acceptedKinds.contains(.image) || acceptedKinds.contains(.file),
           let imageProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
            imageProvider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data, !data.isEmpty,
                      let tempURL = Self.persistTransientDroppedImage(data) else { return }
                let kind: PurahHandoffKind = acceptedKinds.contains(.image) ? .image : .file
                Task { @MainActor in
                    let payload = PurahHandoffPayload.files([tempURL.path], kind: kind)
                    _ = deliver(payload, toPluginId: targetPluginId, store: store, registry: registry)
                }
            }
            return true
        }

        // 3. Non-file URLs
        if acceptedKinds.contains(.url),
           let urlProvider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) {
            urlProvider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                let resolvedString: String?
                if let url = item as? URL {
                    resolvedString = url.absoluteString
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    resolvedString = str
                } else if let str = item as? String {
                    resolvedString = str
                } else {
                    resolvedString = nil
                }
                guard let resolvedString, !resolvedString.isEmpty else { return }
                Task { @MainActor in
                    let payload = PurahHandoffPayload.url(resolvedString)
                    _ = deliver(payload, toPluginId: targetPluginId, store: store, registry: registry)
                }
            }
            return true
        }

        // 3. Plain text
        if acceptedKinds.contains(.text) || acceptedKinds.contains(.url) || acceptedKinds.contains(.color),
           let textProvider = providers.first(where: {
               $0.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                   || $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
           }) {
            let typeId = textProvider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                ? UTType.utf8PlainText.identifier
                : UTType.plainText.identifier
            textProvider.loadItem(forTypeIdentifier: typeId, options: nil) { item, _ in
                let resolvedText: String?
                if let str = item as? String {
                    resolvedText = str
                } else if let data = item as? Data {
                    resolvedText = String(data: data, encoding: .utf8)
                } else {
                    resolvedText = nil
                }
                guard let resolvedText,
                      resolvedText.utf8.count <= PurahHandoffPayload.maximumTextBytes,
                      resolvedText.contains(where: { !$0.isWhitespace }) else { return }
                let trimmed = resolvedText.utf8.count <= 8_192
                    ? resolvedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    : ""
                Task { @MainActor in
                    let payload: PurahHandoffPayload
                    if !acceptedKinds.contains(.text),
                       acceptedKinds.contains(.url),
                       !trimmed.isEmpty,
                       let parsed = URL(string: trimmed),
                       parsed.scheme != nil {
                        payload = PurahHandoffPayload.url(trimmed)
                    } else if !acceptedKinds.contains(.text),
                              acceptedKinds.contains(.color),
                              !trimmed.isEmpty,
                              trimmed.utf8.count <= 64 {
                        payload = PurahHandoffPayload.color(trimmed)
                    } else if acceptedKinds.contains(.text) {
                        payload = PurahHandoffPayload.text(resolvedText)
                    } else {
                        return
                    }
                    _ = deliver(payload, toPluginId: targetPluginId, store: store, registry: registry)
                }
            }
            return true
        }

        return false
    }

    // MARK: - Helpers

    nonisolated private static func persistTransientDroppedImage(_ data: Data) -> URL? {
        let pngData: Data
        if let rep = NSBitmapImageRep(data: data),
           let converted = rep.representation(using: .png, properties: [:]) {
            pngData = converted
        } else {
            pngData = data
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-handoff-drops", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("drop-\(UUID().uuidString).png")
        do {
            try pngData.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }

    // MARK: - Context Factory

    private static func makeContext(
        for pod: SlotPod,
        plugin: any PurahPodPlugin,
        store: PurahWorkspaceStore,
        willExpand: Bool
    ) -> PurahPluginContext {
        let podId = pod.id
        let palette = ThemeManager.shared.palette
        let accent: Color
        if ThemeManager.shared.forceMonochromePods {
            accent = palette.primaryAccent
        } else if let customHex = store.customPodColors[podId], !customHex.isEmpty {
            accent = Color(hex: customHex)
        } else {
            accent = plugin.dynamicAccentColor(store: store) ?? Color(hex: plugin.manifest.defaultColorHex)
        }
        let drawerWidth = store.effectiveDrawerWidth(baseWidth: plugin.manifest.defaultDrawerWidth, podId: podId)
        return PurahPluginContext(
            pod: pod,
            edge: pod.edge,
            railWidth: CGFloat(store.railBarWidth),
            slotHeight: max(plugin.preferredDrawerHeight(store: store), plugin.minimumDrawerHeight(store: store)),
            drawerWidth: drawerWidth,
            isExpanded: willExpand || store.activeDrawerPodId == podId || store.isItemPinned(id: podId),
            isPinned: store.isItemPinned(id: podId),
            accentColor: accent,
            palette: palette,
            store: store,
            requestExpand: { [weak store] in
                store?.activateDrawer(podId: podId, itemId: nil)
            },
            requestDismiss: { [weak store] in
                guard let store, !store.isItemPinned(id: podId) else { return }
                if store.activeDrawerPodId == podId { store.activeDrawerPodId = nil }
                if store.activeDrawerItemId == podId { store.activeDrawerItemId = nil }
            },
            togglePin: { [weak store] in
                store?.togglePin(for: podId)
            }
        )
    }
}

private final class LockedPathCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func append(_ path: String) {
        lock.lock()
        paths.append(path)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }
}
