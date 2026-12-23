import SwiftUI
import AppKit
import PurahCore
import UniformTypeIdentifiers

public struct DropShelfPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "shelf",
        displayName: "Shelf",
        systemIcon: "tray.and.arrow.down.fill",
        author: "Project Purah",
        version: "0.1.0",
        description: "Transient holding area for dragged files and assets",
        defaultEdge: .left,
        preferredZone: .quickFlick,
        ergonomicWeight: 35.0,
        minLengthRatio: 0.16,
        defaultColorHex: "#BF5AF2",
        permissions: [.fileSystem]
    )

    public let state: ShelfPluginState

    public init(state: ShelfPluginState = ShelfPluginState()) {
        self.state = state
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        .solid(color: context.accentColor, hasContent: !state.files.isEmpty)
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(DropShelfDrawerView(state: state, store: context.store))
    }

    public func makeHeaderAccessoryView(context: PurahPluginContext) -> AnyView? {
        let text = state.selectedFileIds.isEmpty
            ? "\(state.files.count)"
            : "\(state.selectedFileIds.count)/\(state.files.count)"
        return AnyView(PurahHeaderBadge(text, tint: context.accentColor))
    }

    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        AnyView(ShelfHeaderTools(state: state, context: context))
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(ShelfPluginSettingsView(state: state, store: store))
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 130.0 }
    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 250.0 }
    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 360.0 }
    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 300.0, maximum: 480.0)
    }

    public var supportedDropTypes: [UTType] {
        [.fileURL, .image, .png, .tiff, .url, .utf8PlainText, .plainText]
    }

    public func onDrop(providers: [NSItemProvider], context: PurahPluginContext) -> Bool {
        let pasteboard = NSPasteboard(name: .drag)
        if ShelfStashDropDelegate.ingestPasteboard(pasteboard, state: state, store: context.store) {
            if let latest = state.files.first {
                context.showToast(String(format: "shelf.stashed".localized, latest.name), "tray.and.arrow.down.fill")
            }
            return true
        }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let directURL = item as? URL {
                        url = directURL
                    } else if let data = item as? Data, let pathString = String(data: data, encoding: .utf8) {
                        url = URL(fileURLWithPath: pathString)
                    } else {
                        url = nil
                    }
                    if let fileURL = url {
                        Task { @MainActor in
                            // A shelf item dropped back on the shelf's rail is a
                            // round trip, not an export.
                            if ShelfDragSession.shared.carriesAny(of: [fileURL]) {
                                ShelfDragSession.shared.claimSelfDrop()
                            }
                            state.addFile(url: fileURL)
                            context.performHaptic(.alignment)
                            context.showToast(String(format: "shelf.stashed".localized, fileURL.lastPathComponent), "tray.and.arrow.down.fill")
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data, !data.isEmpty {
                        Task { @MainActor in
                            if let item = state.addDroppedImageData(data) {
                                context.performHaptic(.alignment)
                                context.showToast(String(format: "shelf.stashed".localized, item.name), "tray.and.arrow.down.fill")
                            }
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url {
                        Task { @MainActor in
                            if let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") {
                                if let item = state.addDroppedWebLink(url) {
                                    context.performHaptic(.alignment)
                                    context.showToast(String(format: "shelf.stashed".localized, item.name), "tray.and.arrow.down.fill")
                                }
                            } else {
                                if ShelfDragSession.shared.carriesAny(of: [url]) {
                                    ShelfDragSession.shared.claimSelfDrop()
                                }
                                state.addFile(url: url)
                                context.performHaptic(.alignment)
                                context.showToast(String(format: "shelf.stashed".localized, url.lastPathComponent), "tray.and.arrow.down.fill")
                            }
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { @MainActor in
                            if let item = state.addDroppedTextSnippet(text) {
                                context.performHaptic(.alignment)
                                context.showToast(String(format: "shelf.stashed".localized, item.name), "tray.and.arrow.down.fill")
                            }
                        }
                    }
                }
            }
        }
        return true
    }

    public var handoffTargets: [PurahHandoffTarget] {
        [
            PurahHandoffTarget(
                id: "add_files",
                title: "handoff.target.add_to_shelf".localized,
                systemImage: "tray.and.arrow.down",
                acceptedKinds: [.file, .image, .url, .text],
                autoExpandDrawer: true
            )
        ]
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        guard targetId == "add_files" else { return false }
        switch payload.kind {
        case .file, .image:
            guard let paths = payload.filePaths, !paths.isEmpty else { return false }
            let outcome = state.ingest(urls: paths.map { URL(fileURLWithPath: $0) }, mode: .link)
            return !outcome.itemIDs.isEmpty
        case .url:
            guard let rawURL = payload.url, let url = URL(string: rawURL) else { return false }
            guard state.addDroppedWebLink(url) != nil else { return false }
            context.store._shelfFiles = state.files
            return true
        case .text:
            guard let text = payload.displayText else { return false }
            guard state.addDroppedTextSnippet(text) != nil else { return false }
            context.store._shelfFiles = state.files
            return true
        case .color:
            return false
        }
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let files = state.files
        guard !files.isEmpty else { return nil }
        let totalSize = ByteCountFormatter.string(fromByteCount: state.totalByteCount, countStyle: .file)
        let lines = files.prefix(10).map { item -> String in
            let star = item.isFavorite ? "★ " : ""
            let ext = item.fileExtension.isEmpty ? "" : ".\(item.fileExtension)"
            let size = item.sizeDescription.isEmpty ? "" : " (\(item.sizeDescription))"
            let extTag = ext.isEmpty ? "" : "\(ext), "
            return "\(star)\(item.name)\(size) [\(extTag)\(item.ingestMode.rawValue)]"
        }
        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "Drop Shelf",
            summary: "\(files.count) stashed items (\(totalSize))",
            items: Array(lines)
        )
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        [
            PurahAIActionDescriptor(
                actionId: "stash_text",
                podId: manifest.id,
                title: "Stash Text on Shelf",
                description: "Save a text snippet as a file on Drop Shelf",
                parameters: [
                    PurahAIActionParameter(name: "content", type: "string", description: "Text content to stash", required: true)
                ],
                parametersHint: "content (required)",
                requiresApproval: true
            ),
            PurahAIActionDescriptor(
                actionId: "stash_url",
                podId: manifest.id,
                title: "Stash URL on Shelf",
                description: "Save a web link (.webloc) on Drop Shelf",
                parameters: [
                    PurahAIActionParameter(name: "url", type: "string", description: "HTTP/HTTPS URL to stash", required: true)
                ],
                parametersHint: "url (required)",
                requiresApproval: true
            ),
            PurahAIActionDescriptor(
                actionId: "stash_file",
                podId: manifest.id,
                title: "Stash File on Shelf",
                description: "Link a local file path onto Drop Shelf",
                parameters: [
                    PurahAIActionParameter(name: "path", type: "string", description: "Local file path to link", required: true)
                ],
                parametersHint: "path (required)",
                requiresApproval: true
            )
        ]
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        switch actionId {
        case "stash_text":
            let content = (parameters["content"] ?? parameters["text"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else {
                return .failure("Shelf text stash requires non-empty 'content'.")
            }
            guard let item = state.addDroppedTextSnippet(content) else {
                return .failure("Failed to stash text snippet on Shelf.")
            }
            store._shelfFiles = state.files
            return .success("Stashed text snippet \"\(item.name)\" on Shelf.")

        case "stash_url":
            let rawURL = (parameters["url"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawURL.isEmpty,
                  let parsedURL = URL(string: rawURL),
                  let scheme = parsedURL.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  parsedURL.host != nil else {
                return .failure("Shelf URL stash requires a valid http/https 'url'.")
            }
            guard let item = state.addDroppedWebLink(parsedURL) else {
                return .failure("Failed to stash web link on Shelf.")
            }
            store._shelfFiles = state.files
            return .success("Stashed link \"\(item.name)\" on Shelf.")

        case "stash_file":
            let rawPath = (parameters["path"] ?? parameters["filePath"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPath.isEmpty else {
                return .failure("Shelf file stash requires a local 'path'.")
            }
            let expanded = (rawPath as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: expanded) else {
                return .failure("File not found at '\(rawPath)'.")
            }
            let fileURL = URL(fileURLWithPath: expanded)
            guard let item = state.addFile(url: fileURL, mode: .link) else {
                return .failure("Failed to link '\(rawPath)' onto Shelf.")
            }
            store._shelfFiles = state.files
            return .success("Stashed file \"\(item.name)\" on Shelf.")

        default:
            return .failure("Unknown Shelf action '\(actionId)'.")
        }
    }
}

// MARK: - Header tools

/// Zip, select-all and clear used to be a second row of text chips inside the
/// drawer, on top of the file list. They are three verbs, so they are three
/// icons in the one row that already holds every other verb.
struct ShelfHeaderTools: View {
    let state: ShelfPluginState
    let context: PurahPluginContext
    private let injectedArmer: PurahTwoTapDestructiveArmer?

    /// Clearing the shelf is not undoable from inside Purah, and the trash
    /// sits one click from Select All and Zip. The first click arms it; the
    /// second one clears.
    @State private var ownedArmer = PurahTwoTapDestructiveArmer()

    init(
        state: ShelfPluginState,
        context: PurahPluginContext,
        armer: PurahTwoTapDestructiveArmer? = nil
    ) {
        self.state = state
        self.context = context
        self.injectedArmer = armer
    }

    private var activeArmer: PurahTwoTapDestructiveArmer {
        injectedArmer ?? ownedArmer
    }

    private var allSelected: Bool {
        !state.files.isEmpty && state.selectedFileIds.count == state.files.count
    }

    func performClearTap() {
        activeArmer.handleTap(onArm: emitArmHint, onConfirm: clearShelf)
    }

    private func emitArmHint() {
        context.performHaptic(.alignment)
        context.showToast("destructive.tapAgainToast".localized, "trash.fill")
    }

    private func clearShelf() {
        state.clear()
        context.store._shelfFiles = state.files
        context.performHaptic(.levelChange)
        context.showToast("dropshelf.clearedToast".localized, "trash")
    }

    var body: some View {
        PurahHeaderGroup {
            PurahHeaderButton(
                systemImage: allSelected ? "checkmark.circle.fill" : "checkmark.circle",
                help: allSelected ? "dropshelf.deselectAll".localized : "dropshelf.selectAll".localized,
                tint: context.accentColor,
                isActive: allSelected
            ) {
                if allSelected {
                    state.clearSelection()
                } else {
                    state.selectAll()
                }
                context.performHaptic(.alignment)
            }

            PurahHeaderButton(systemImage: "archivebox", help: "dropshelf.zipHelp".localized) {
                if let zipItem = state.compressFilesToZip() {
                    context.store._shelfFiles = state.files
                    context.performHaptic(.levelChange)
                    context.showToast(
                        DailyPodsUXCopy.format("dropshelf.createdZipToast", fallback: "Created %@", zipItem.name),
                        "archivebox.fill"
                    )
                }
            }

            PurahHeaderDestructiveConfirmButton(
                armer: activeArmer,
                restingHelp: "\("dropshelf.clearAll".localized) — \("destructive.twoTapHelp".localized)",
                armedHelp: "destructive.confirmClearHelp".localized,
                onArm: emitArmHint,
                onConfirm: clearShelf
            )
        }
    }
}

// MARK: - Reactive Live Rail Bar View for Music Plugin

public struct ShelfPluginSettingsView: View {
    public let state: ShelfPluginState
    public let store: PurahWorkspaceStore

    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(state: ShelfPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "shelf") as? DropShelfPlugin)?.state ?? ShelfPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Card 1: Drop Shelf Behavior
            PurahPluginSettingsCard(
                title: "Drop Shelf Behavior",
                subtitle: "Temporary drag-and-drop workspace and stash files",
                icon: "tray.and.arrow.down.fill",
                iconColor: tokens.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("shelf.settings.autoRemoveOnDrag".localized)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("shelf.settings.autoRemoveSubtitle".localized)
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { state.autoRemoveOnDrag },
                            set: {
                                state.autoRemoveOnDrag = $0
                                state.save()
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .purahRowAccessibility("shelf.settings.autoRemoveOnDrag".localized, detail: "shelf.settings.autoRemoveSubtitle".localized)
                    }
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                            .fill(tokens.controlFill.opacity(0.55))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 0.8)
                    )

                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc.fill")
                                .font(.system(size: 10))
                                .foregroundColor(tokens.hudSecondaryInk)
                            Text(String(format: "shelf.settings.stashedFiles".localized, state.files.count))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(tokens.hudPrimaryInk)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(tokens.controlFill.opacity(0.55))
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                        Spacer()

                        let starredCount = state.files.filter { $0.isFavorite }.count
                        if starredCount > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.warningAccent)
                                Text(String(format: "shelf.settings.starred".localized, starredCount))
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .foregroundColor(tokens.warningAccent)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(tokens.warningAccent.opacity(0.1))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                    .stroke(tokens.warningAccent.opacity(0.25), lineWidth: 0.8)
                            )
                        }
                    }
                }
            }

        }
    }
}

