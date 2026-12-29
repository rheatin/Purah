// Sources/PurahApp/AppDelegate.swift
import AppKit
import Darwin
import SwiftUI
import PurahCore
import PurahUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    public weak static var active: AppDelegate?

    public let store: PurahWorkspaceStore

    public convenience override init() {
        self.init(store: PurahWorkspaceStore())
    }

    public init(store: PurahWorkspaceStore) {
        self.store = store
        super.init()
    }
    var coordinator: ScreenEdgeCoordinator?
    var mouseMonitor: EdgeMouseMonitor?
    var alertDeliveryMonitor: AlertDeliveryMonitor?
    var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    private var preferencesWindow: NSWindow?
    private var updaterWindow: NSWindow?
    private var restorePreferencesAfterSculpting: Bool = false
    private var terminationSignalSource: DispatchSourceSignal?
    private let railWindowRebuild = RunLoopActionCoalescer()
    private lazy var menuHeaderIcon: NSImage? = {
        if let iconURL = Bundle.module.url(forResource: "AppIcon", withExtension: "png"),
           let img = NSImage(contentsOf: iconURL) {
            img.size = NSSize(width: 16, height: 16)
            img.cacheMode = .never
            return img
        }
        return nil
    }()

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Self.active = self
        NSApp.setActivationPolicy(.accessory) // Persistent menu bar accessory app without dock icon
        ThemeManager.shared.applySystemAppearance()
        setupMainMenu()

        // External plugins must be re-registered BEFORE `bindStore`: bindStore
        // ends with the orphan prune, and a plugin that has not been restored
        // yet looks exactly like one that was uninstalled.
        PluginDynamicLoader.shared.restoreInstalledPlugins(into: store)
        JSPluginLoader.shared.restoreInstalledPlugins(into: store)
        PluginRegistry.shared.bindStore(store)
        TransientHUDController.shared.store = store
        PurahContextMenuController.shared.store = store
        ClipboardHoverPreviewController.shared.store = store

        // `??` needs its loopback listener and managed zsh files ready before a
        // shell starts. Warming them now keeps that wait off the terminal's
        // launch path (and off the main thread).
        Task.detached(priority: .utility) {
            TerminalShellIntegration.prewarm()
        }

        // The marketplace reads a published index. Until a catalog repo exists
        // there is no URL to point at, and leaving the provider unconfigured is
        // the honest state: the grid shows built-ins only and the Refresh
        // control explains why it is disabled.
        PluginCatalogService.shared.configure(provider: PluginCatalogService.productionProvider)

        let coord = ScreenEdgeCoordinator(store: store)
        self.coordinator = coord

        let monitor = EdgeMouseMonitor(store: store, coordinator: coord)
        self.mouseMonitor = monitor
        monitor.start()

        // Register rail capacity warning toast callback via TransientHUD
        store.onCapacityWarningToast = { message in
            TransientHUDController.shared.showWarning(message: message)
        }
        store.onToast = { message, icon in
            TransientHUDController.shared.showWarning(message: message, icon: icon)
        }
        store.onAlertToast = { message, icon in
            TransientHUDController.shared.showWarning(message: message, icon: icon, playsSound: false)
        }
        store.onAlertSound = { [weak store] podId in
            _ = store?.triggerToastSound(forPodId: podId)
        }
        let alertDeliveryMonitor = AlertDeliveryMonitor(store: store)
        alertDeliveryMonitor.start()
        self.alertDeliveryMonitor = alertDeliveryMonitor

        // Register direct plugin settings callback
        store.onRequestOpenPluginSettings = { [weak self] pluginId in
            self?.showPreferences(initialTab: .market, initialPluginId: pluginId)
        }

        // Connect pod enable/disable changes to plugin lifecycle and single-rail sleep
        store.onPodEnabledChanged = { [weak self] podId, isEnabled in
            guard let self = self else { return }
            if isEnabled {
                PluginRegistry.shared.mountPlugin(id: podId, store: self.store)
            } else {
                PluginRegistry.shared.unmountPlugin(id: podId, store: self.store)
            }
            self.scheduleRailWindowRebuild()
        }

        store.onWindowsRebuildNeeded = { [weak self] in
            self?.scheduleRailWindowRebuild()
        }

        store.onLiveRailEditingChanged = { [weak self] isEditing in
            guard let self = self else { return }
            if isEditing {
                if self.preferencesWindow?.isVisible == true {
                    self.restorePreferencesAfterSculpting = true
                    self.preferencesWindow?.orderOut(nil)
                }
                self.coordinator?.rebuildWindows()
            } else {
                self.coordinator?.rebuildWindows()
                if self.restorePreferencesAfterSculpting {
                    self.restorePreferencesAfterSculpting = false
                    self.preferencesWindow?.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            self.rebuildMenu()
        }

        store.onRequestExpandCanvas = { [weak self] edge in
            self?.coordinator?.expandCanvas(for: edge)
            self?.coordinator?.setInteractive(true, for: edge)
        }

        store.onRequestDismissCanvas = { [weak self] edge in
            guard let self else { return }
            let targetEdges: [MountEdge] = edge.map { [$0] } ?? [.left, .right]
            for targetEdge in targetEdges {
                if !self.store.hasPinnedItem(on: targetEdge) {
                    self.coordinator?.setInteractive(false, for: targetEdge)
                    self.coordinator?.collapseCanvas(for: targetEdge)
                }
            }
        }

        // Register global freeze/unfreeze hotkey shortcut
        GlobalHotKeyManager.shared.register(shortcut: store.hotKeyShortcut) { [weak self] in
            self?.toggleFreezeMode()
        }

        GlobalHotKeyManager.shared.registerSculptor(shortcut: store.sculptorHotKeyShortcut) { [weak self] in
            self?.toggleLiveRailSculptor()
        }

        store.onAIQuickAskHotKeySettingsChanged = { [weak self] in
            self?.syncAIQuickAskHotKeyRegistration()
        }
        syncAIQuickAskHotKeyRegistration()

        // Switches the active profile to the one the frontmost app is listed
        // under. Bound after the store's callbacks are wired, because applying a
        // profile asks for a window rebuild.
        AppProfileSwitchService.shared.bindStore(store)

        setupStatusItem()

        // Post-launch memory optimization:
        // Automatically reclaim cold-start font caches, Nib decoders, and launch framebuffer dirt 1.5s after launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            autoreleasepool {
                SystemMusicSyncService.shared.clearArtworkCache()
            }
        }

        // A previous run may have quit to install an update and failed. The
        // install script recorded why; say it once instead of leaving the user
        // to wonder why the app vanished and came back as the same version.
        if let installFailure = UpdateInstallMarker.readAndClear() {
            DiagnosticLogger.shared.warn("Updater", "Previous in-place update failed: \(installFailure)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                TransientHUDController.shared.showWarning(
                    message: String(format: "updater.installFailed".localized, installFailure),
                    icon: "exclamationmark.triangle.fill",
                    durationSeconds: 6.0
                )
            }
        }

        // Builds up to v0.9.1 were ad-hoc signed, so macOS keyed their TCC
        // grants to the cdhash. The first certificate-signed release looks like
        // a new app and re-prompts once. Nothing can carry the grant across,
        // but the person can be told why — otherwise the prompt reads as a bug.
        announceSigningIdentityChangeIfNeeded()

        // A run that never reached `applicationWillTerminate` left its marker
        // behind: a crash, a force quit, or a power loss. Offer a direct
        // one-click jump into Settings → Diagnostics so the user can inspect
        // `crash-log.txt`, reveal `.ips` reports, or file an issue.
        let previousRunEndedAbruptly = LaunchHealthMarker.noteLaunch()
        if previousRunEndedAbruptly {
            DiagnosticLogger.shared.warn("Lifecycle", "Previous run ended without a clean exit.")
            if !PurahWorkspaceStore.isTestingEnvironment {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.presentUncleanExitAlert()
                }
            }
        }

        if !PurahWorkspaceStore.isTestingEnvironment {
            installTerminationSignalHandler()
        }

        // Silent auto-check at launch (+8s, with a 90s retry if boot Wi-Fi wasn't
        // ready), every 4 hours, and on wake from sleep whenever 4h have elapsed.
        // Refreshes the menu bar update badge and surfaces the dialog on the
        // active Space once per newly discovered version.
        if !PurahWorkspaceStore.isTestingEnvironment {
            AppUpdaterManager.shared.startPeriodicChecks(
                interval: AppUpdaterManager.periodicCheckInterval,
                initialDelay: 8
            ) { [weak self] in
                guard let self else { return }
                self.rebuildMenu()
                guard self.updaterWindow?.isVisible != true else { return }
                self.presentUpdaterWindow()
            }
        }

        DiagnosticLogger.shared.info("Lifecycle", "Application launch completed successfully")

        if !store.hasCompletedOnboarding && !PurahWorkspaceStore.isTestingEnvironment {
            DispatchQueue.main.async {
                self.store.startInteractiveOnboarding(clearAllPods: false)
            }
        }
    }

    private func announceSigningIdentityChangeIfNeeded() {
        guard !PurahWorkspaceStore.isTestingEnvironment else { return }
        let defaults = UserDefaults.standard
        let hasRunBefore = defaults.bool(forKey: "purah.hasCompletedOnboarding")
        let outcome = SigningIdentityChangeNotice.noteLaunch(
            currentFingerprint: CodeSigning.certificateFingerprint(ofBundleAt: Bundle.main.bundleURL),
            hasRunBefore: hasRunBefore,
            defaults: defaults
        )
        guard outcome != .none else { return }
        DiagnosticLogger.shared.info("Lifecycle", "Signing identity changed: \(outcome.rawValue)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            TransientHUDController.shared.showWarning(
                message: "permissions.signingIdentityChanged".localized,
                icon: "key.fill",
                playsSound: false,
                durationSeconds: 6
            )
        }
    }

    internal func makeUncleanExitAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "lifecycle.uncleanExit.title".localized
        alert.informativeText = "lifecycle.uncleanExit".localized
        alert.addButton(withTitle: "lifecycle.uncleanExit.openDiagnostics".localized)
        alert.addButton(withTitle: "lifecycle.uncleanExit.dismiss".localized)
        return alert
    }

    internal func handleUncleanExitAlertResponse(
        _ response: NSApplication.ModalResponse,
        openDiagnostics: (() -> Void)? = nil
    ) {
        guard response == .alertFirstButtonReturn else { return }
        if let openDiagnostics {
            openDiagnostics()
        } else {
            showPreferences(initialTab: .diagnostics)
        }
    }

    private func presentUncleanExitAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let response = makeUncleanExitAlert().runModal()
        handleUncleanExitAlertResponse(response)
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let parsed = PurahURLCommand.parse(url) else {
                DiagnosticLogger.shared.info("URLScheme", "Ignored unrecognized URL: \(url.scheme ?? "nil")://\(url.host ?? "")")
                continue
            }
            // External purah:// links can be triggered by any webpage or process;
            // never auto-spend AI tokens without explicit in-app confirmation.
            let command: PurahURLCommand
            if case .askAI(let prompt, _) = parsed {
                command = .askAI(prompt: prompt, autoSend: false)
            } else {
                command = parsed
            }
            handleURLCommand(command)
        }
    }

    public func handleURLCommand(_ command: PurahURLCommand) {
        DiagnosticLogger.shared.info("URLScheme", "Executing URL command: \(command)")
        switch command {
        case .openDrawer(let podId):
            guard !store.isRailsFrozen else {
                DiagnosticLogger.shared.info("URLScheme", "Ignored openDrawer(\(podId)) while rails are frozen")
                return
            }
            guard store.pods.contains(where: { $0.id == podId && $0.isEnabled }) else { return }
            store.activateDrawer(podId: podId)

        case .closeDrawer:
            store.dismissActiveDrawer()

        case .toggleFreeze:
            toggleFreezeMode()

        case .openSettings(let tab, let pluginId):
            let resolvedTab = tab.flatMap { PreferencesTab(rawValue: $0.lowercased()) } ?? .general
            showPreferences(initialTab: resolvedTab, initialPluginId: pluginId)

        case .createNote(let title, let content, let tag):
            guard store.pods.contains(where: { $0.id == "notes" && $0.isEnabled }) else { return }
            if let notesPlugin = PluginRegistry.shared.plugin(for: "notes") as? QuickNotesPlugin {
                _ = notesPlugin.state.createNote(title: title, tag: tag, content: content)
            }
            guard !store.isRailsFrozen else {
                DiagnosticLogger.shared.info("URLScheme", "Created note without opening drawer while rails are frozen")
                return
            }
            store.activateDrawer(podId: "notes")

        case .askAI(let prompt, let autoSend):
            guard !store.isRailsFrozen else {
                DiagnosticLogger.shared.info("URLScheme", "Ignored askAI while rails are frozen")
                return
            }
            guard store.pods.contains(where: { $0.id == "ai" && $0.isEnabled }) else { return }
            store.activateDrawer(podId: "ai")
            if let aiPlugin = PluginRegistry.shared.plugin(for: "ai") as? AIAssistantPlugin {
                if autoSend {
                    aiPlugin.state.sendPrompt(prompt)
                } else {
                    aiPlugin.state.currentInputText = prompt
                }
            }

        case .switchProfile(let nameOrId):
            let trimmed = nameOrId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let profiles = store.contextProfiles.profiles
            let match = profiles.first(where: { $0.id.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame })
                ?? profiles.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
            guard let match else { return }
            store.applyProfile(id: match.id)
            rebuildMenu()

        case .switchTheme(let themeId):
            let packs = ThemeManager.shared.packStore.allPacks
            let match = packs.first(where: { $0.id.caseInsensitiveCompare(themeId) == .orderedSame })
                ?? packs.first(where: { $0.name.caseInsensitiveCompare(themeId) == .orderedSame })
            guard let match else { return }
            ThemeManager.shared.selectThemePack(id: match.id)
            rebuildMenu()
        }
    }

    @objc public func toggleFreezeMode() {
        store.toggleFreezeRails()
        let frozen = store.isRailsFrozen
        coordinator?.setFrozen(frozen)
        mouseMonitor?.setFrozen(frozen)
        TransientHUDController.shared.show(isFrozen: frozen, shortcut: store.hotKeyShortcut.displayString)
        updateStatusItemForFreeze()
        DiagnosticLogger.shared.info("Lifecycle", "Global rails freeze mode toggled: \(frozen ? "frozen" : "unfrozen")")
    }

    private func syncAIQuickAskHotKeyRegistration() {
        if store.isAIQuickAskHotKeyEnabled {
            GlobalHotKeyManager.shared.registerQuickAsk(shortcut: store.aiQuickAskHotKeyShortcut) { [weak self] in
                self?.triggerAIQuickAsk()
            }
        } else {
            GlobalHotKeyManager.shared.unregisterQuickAsk()
        }
    }

    @objc public func triggerAIQuickAsk() {
        guard !store.isRailsFrozen else {
            DiagnosticLogger.shared.info("Hotkey", "Ignored AI Quick-Ask while rails are frozen")
            return
        }
        if store.isLiveRailEditingMode {
            store.setLiveRailEditingMode(false)
        }
        guard let aiPod = store.pods.first(where: { $0.id == "ai" && $0.isEnabled }) else { return }

        // Capture frontmost external app window & AX selection before activating Purah.
        let capturedL1 = AmbientPerceptionService.shared.captureLightContext(allowAXSelection: true)

        let aiPlugin = PluginRegistry.shared.plugin(for: "ai") as? AIAssistantPlugin
        aiPlugin?.state.prepareQuickAsk(capturedContext: capturedL1)

        let steppedItemId: String? = {
            guard let aiPlugin, aiPlugin.isDecomposed(store: store) else { return nil }
            return aiPlugin.subItemId(at: 0, store: store)
        }()

        store.activateDrawerForHandoff(podId: "ai", itemId: steppedItemId)
        coordinator?.expandCanvas(for: aiPod.edge)
        coordinator?.setInteractive(true, for: aiPod.edge)
        coordinator?.makeKeyWindow(for: aiPod.edge)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func updateStatusItemForFreeze() {
        let frozen = store.isRailsFrozen
        if let button = statusItem?.button {
            let iconName = frozen ? "eye.slash.fill" : "circle.grid.2x1.fill"
            button.image = NSImage(systemSymbolName: iconName, accessibilityDescription: "Purah Pad")
            button.image?.isTemplate = true
        }
        rebuildMenu()
    }

    private func setupMainMenu() {
        if NSApp.mainMenu == nil {
            let mainMenu = NSMenu()

            // Application Menu
            let appMenu = NSMenu()
            let appMenuItem = NSMenuItem(title: "Purah", action: nil, keyEquivalent: "")
            appMenuItem.submenu = appMenu
            mainMenu.addItem(appMenuItem)

            // Edit Menu (Standard Cocoa ⌘C, ⌘V, ⌘X, ⌘A, ⌘Z, ⇧⌘Z)
            let editMenu = NSMenu(title: "Edit")
            editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
            let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
            editMenu.addItem(redoItem)
            editMenu.addItem(NSMenuItem.separator())
            editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
            editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
            let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
            editMenuItem.submenu = editMenu
            mainMenu.addItem(editMenuItem)

            NSApp.mainMenu = mainMenu
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusItemForFreeze()
    }

    private static let updateBadgeIdentifier = NSUserInterfaceItemIdentifier("purah.status.updateBadge")

    public func rebuildMenu() {
        let frozen = store.isRailsFrozen
        let pendingVersion = AppUpdaterManager.shared.pendingUpdateVersion
        if let button = statusItem?.button {
            let iconName = frozen ? "eye.slash.fill" : "circle.grid.2x1.fill"
            button.image = NSImage(systemSymbolName: iconName, accessibilityDescription: "Purah Pad")
            button.image?.isTemplate = true
            button.toolTip = pendingVersion.map {
                String(format: "menu.updateAvailableTooltip".localized, $0)
            }
            updateStatusItemBadge(on: button, visible: pendingVersion != nil)
        }

        // Reuse the menu instead of replacing it: a swap beneath an open menu
        // leaves the visible one stale, and `menuNeedsUpdate` rebuilds this
        // object in place every time it opens — which is also how a language
        // change made in Settings reaches titles that were baked at launch.
        let menu = statusMenu ?? NSMenu()
        menu.removeAllItems()
        menu.delegate = self

        // App Title Item
        let headerItem = NSMenuItem(title: "app.name".localized, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        headerItem.image = menuHeaderIcon
        menu.addItem(headerItem)
        menu.addItem(NSMenuItem.separator())

        // Preferences / Settings
        let prefItem = NSMenuItem(title: "menu.openSimulator".localized, action: #selector(openPreferences), keyEquivalent: ",")
        prefItem.target = self
        menu.addItem(prefItem)

        // Live Rail Sculptor on Screen
        let sculptorTitle = "\("sculptor.menuItem".localized) (\(store.sculptorHotKeyShortcut.displayString))"
        let sculptorItem = NSMenuItem(title: sculptorTitle, action: #selector(toggleLiveRailSculptor), keyEquivalent: "")
        sculptorItem.target = self
        sculptorItem.state = store.isLiveRailEditingMode ? .on : .off
        menu.addItem(sculptorItem)

        // Freeze / Unfreeze Rails
        let freezeKey = frozen ? "menu.unfreezeRails" : "menu.freezeRails"
        let freezeTitle = "\(freezeKey.localized) (\(store.hotKeyShortcut.displayString))"
        let freezeItem = NSMenuItem(title: freezeTitle, action: #selector(toggleFreezeMode), keyEquivalent: "")
        freezeItem.target = self
        menu.addItem(freezeItem)

        // Mouse-first quick-switchers (Context Profiles & Themes — 2 clicks, zero keyboard)
        let savedProfiles = store.contextProfiles.profiles
        if !savedProfiles.isEmpty {
            let profileParent = NSMenuItem(title: "menu.switchProfile".localized, action: nil, keyEquivalent: "")
            let profileSubmenu = NSMenu(title: "menu.switchProfile".localized)
            let activeProfileId = store.contextProfiles.activeProfileId
            for profile in savedProfiles {
                let item = NSMenuItem(
                    title: profile.name,
                    action: #selector(selectProfileFromMenu(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = profile.id.uuidString
                item.state = (profile.id == activeProfileId) ? .on : .off
                profileSubmenu.addItem(item)
            }
            profileParent.submenu = profileSubmenu
            menu.addItem(profileParent)
        }

        let themePacks = ThemeManager.shared.packStore.allPacks
        if !themePacks.isEmpty {
            let themeParent = NSMenuItem(title: "menu.switchTheme".localized, action: nil, keyEquivalent: "")
            let themeSubmenu = NSMenu(title: "menu.switchTheme".localized)
            let activeThemeId = ThemeManager.shared.activeThemePackId
            for pack in themePacks {
                let item = NSMenuItem(
                    title: pack.name,
                    action: #selector(selectThemeFromMenu(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = pack.id
                item.state = (pack.id == activeThemeId) ? .on : .off
                themeSubmenu.addItem(item)
            }
            themeParent.submenu = themeSubmenu
            menu.addItem(themeParent)
        }

        // Check for updates (prominently highlights available version when pending)
        let updateTitle: String
        if let pendingVersion {
            updateTitle = String(format: "menu.updateAvailable".localized, pendingVersion)
        } else {
            updateTitle = "menu.checkUpdates".localized
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(openUpdater), keyEquivalent: "u")
        updateItem.target = self
        if pendingVersion != nil {
            updateItem.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: updateTitle)
        }
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())

        // Quit
        let quitItem = NSMenuItem(title: "menu.quit".localized, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        self.statusMenu = menu
        statusItem?.menu = menu
    }

    // MARK: - NSMenuDelegate

    /// The status menu is drawn from live state (frozen or not, current
    /// shortcut, current language), so it is rebuilt just before it opens.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    /// Self-heal safety net when the user clicks the menu bar status item:
    /// if WindowServer stranded an unfrozen rail off the active Space, bring it back.
    public func menuWillOpen(_ menu: NSMenu) {
        if !store.isRailsFrozen {
            coordinator?.ensureRailsVisibleIfNeeded(forceRejoinSpaces: false)
        }
    }

    @objc private func openPreferences() {
        if store.isLiveRailEditingMode {
            store.setLiveRailEditingMode(false)
        }
        showPreferences(initialTab: .general)
    }

    @objc private func toggleLiveRailSculptor() {
        store.toggleLiveRailEditingMode()
        DiagnosticLogger.shared.info("Lifecycle", "Live rail sculptor toggled: \(store.isLiveRailEditingMode ? "active" : "inactive")")
    }

    @objc private func selectProfileFromMenu(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let uuid = UUID(uuidString: idString) else { return }
        store.applyProfile(id: uuid)
        rebuildMenu()
    }

    @objc private func selectThemeFromMenu(_ sender: NSMenuItem) {
        guard let themeId = sender.representedObject as? String else { return }
        ThemeManager.shared.selectThemePack(id: themeId)
        rebuildMenu()
    }

    private func showPreferences(initialTab: PreferencesTab, initialPluginId: String? = nil) {
        DiagnosticLogger.shared.info("Lifecycle", "Preferences opened (tab: \(initialTab), plugin: \(initialPluginId ?? "none"))")
        if preferencesWindow == nil {
            let prefView = PreferencesView(store: store, initialTab: initialTab, initialPluginId: initialPluginId)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1000, height: 740),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.minSize = NSSize(width: 900, height: 620)
            window.title = "Purah - " + "settings.title".localized
            window.titlebarAppearsTransparent = true
            window.center()
            window.hidesOnDeactivate = false
            window.contentView = NSHostingView(rootView: prefView)
            window.isReleasedWhenClosed = false
            window.delegate = self
            preferencesWindow = window
        } else {
            let prefView = PreferencesView(store: store, initialTab: initialTab, initialPluginId: initialPluginId)
            preferencesWindow?.contentView = NSHostingView(rootView: prefView)
        }
        preferencesWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openUpdater() {
        presentUpdaterWindow()
        Task {
            await AppUpdaterManager.shared.checkForUpdates(force: true)
        }
    }

    private func presentUpdaterWindow() {
        if updaterWindow == nil {
            let updateView = AppUpdateDialogView(updater: AppUpdaterManager.shared) { [weak self] in
                self?.updaterWindow?.close()
            }
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "updater.title".localized
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = .clear
            window.isOpaque = false
            window.center()
            window.contentView = NSHostingView(rootView: updateView)
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            updaterWindow = window
        }
        updaterWindow?.orderFrontRegardless()
        updaterWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updateStatusItemBadge(on button: NSStatusBarButton, visible: Bool) {
        let existing = button.subviews.first { $0.identifier == Self.updateBadgeIdentifier }
        guard visible else {
            existing?.removeFromSuperview()
            return
        }
        let dot: NSView
        if let existing {
            dot = existing
        } else {
            let badge = NSView(frame: NSRect(x: 0, y: 0, width: 5.5, height: 5.5))
            badge.identifier = Self.updateBadgeIdentifier
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 2.75
            badge.layer?.backgroundColor = NSColor.systemOrange.cgColor
            badge.autoresizingMask = [.minXMargin, .minYMargin]
            button.addSubview(badge)
            dot = badge
        }
        let bounds = button.bounds
        let x = max(bounds.width - 7.5, 14)
        let y = max(bounds.height - 8.5, 11)
        dot.frame = NSRect(x: x, y: y, width: 5.5, height: 5.5)
    }

    private func scheduleRailWindowRebuild() {
        railWindowRebuild.schedule { [weak self] in
            self?.coordinator?.rebuildWindows()
        }
    }

    @objc private func autoLayout() {
        store.autoLayoutAll()
        coordinator?.rebuildWindows()
    }

    public func windowWillClose(_ notification: Notification) {
        if let closingWin = notification.object as? NSWindow {
            if closingWin === preferencesWindow {
                preferencesWindow?.contentView = nil
                preferencesWindow = nil
            } else if closingWin === updaterWindow {
                updaterWindow?.contentView = nil
                updaterWindow = nil
            }
        }
    }

    private func installTerminationSignalHandler() {
        terminationSignalSource?.cancel()
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                NSApp.terminate(nil)
            }
        }
        source.resume()
        terminationSignalSource = source
    }

    public func applicationWillTerminate(_ notification: Notification) {
        terminationSignalSource?.cancel()
        terminationSignalSource = nil
        AppUpdaterManager.shared.stopPeriodicChecks()
        JSPluginLoader.shared.stopAllWatchers()
        PluginDynamicLoader.shared.shutdownAllOutOfProcessHosts()
        alertDeliveryMonitor?.stop()
        SystemAudioLiveMonitor.shared.stop()
        VitalsKeepAwakeService.shared.shutdown()
        HardwareVitalsService.shared.saveHistoryToDisk()
        SystemClipboardSyncService.shared.flushPendingSave()
        store.savePersistentState()
        LaunchHealthMarker.noteCleanExit()
    }
}
