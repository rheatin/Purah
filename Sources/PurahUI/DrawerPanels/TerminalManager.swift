// Sources/PurahUI/DrawerPanels/TerminalManager.swift
import AppKit
import Foundation
import SwiftUI
import SwiftTerm
import PurahCore

// MARK: - Stable Terminal Container View
/// Container NSView that shields its child terminal from transient zero-sized frames
/// when drawers collapse, glide, or close, preserving the scrollback buffer and active shell.
public final class StableTerminalContainerView: NSView {
    public override func resizeSubviews(withOldSize oldSize: NSSize) {
        syncChildTerminalFrames()
    }

    public override func layout() {
        super.layout()
        syncChildTerminalFrames()
    }

    func syncChildTerminalFrames() {
        let size = bounds.size
        // Block degenerate sizes (e.g. 0x0) that would collapse the terminal to 2x1
        guard size.width >= 10, size.height >= 10 else { return }

        let inset: CGFloat = 4.0
        let terminalFrame = bounds.insetBy(dx: inset, dy: inset)
        for child in subviews {
            if let term = child as? PurahTerminalView {
                if term.frame != terminalFrame {
                    term.frame = terminalFrame
                }
                term.syncProcessWindowSize()
            } else if child is LocalProcessTerminalView {
                child.frame = terminalFrame
            } else {
                child.frame = bounds
            }
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        syncChildTerminalFrames()
        // When reopened on rail expansion, force redraw so SwiftTerm refreshes the terminal screen
        for child in subviews {
            child.needsDisplay = true
        }
    }
}

// MARK: - Purah Terminal View
/// Enhanced terminal view providing:
/// 1. Reliable ⌘C / ⌘V / ⌘A / ⌘K keyboard shortcut routing
/// 2. Smooth edge auto-scrolling during mouse drag selection (top-to-bottom and bottom-to-top)
/// 3. Native contextual menu (Copy, Paste, Select All, Clear Buffer)
/// 4. Strict zero-memory-leak lifecycle (removes monitors & invalidates timers on teardown)
open class PurahTerminalView: LocalProcessTerminalView {
    private var autoScrollTimer: Timer?
    private var activeScrollLines: Int?
    private var mouseMonitorToken: Any?
    private var isDragging: Bool = false

    open override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopAutoScroll()
            if let token = mouseMonitorToken {
                NSEvent.removeMonitor(token)
                mouseMonitorToken = nil
            }
        }
    }

    open override func removeFromSuperview() {
        stopAutoScroll()
        if let token = mouseMonitorToken {
            NSEvent.removeMonitor(token)
            mouseMonitorToken = nil
        }
        super.removeFromSuperview()
    }

    private var lastSyncedCols: Int = -1
    private var lastSyncedRows: Int = -1

    open override func viewDidMoveToWindow() {
        guard !PurahWorkspaceStore.isTestingEnvironment else { return }
        super.viewDidMoveToWindow()
        guard window != nil else {
            PurahContextMenuController.shared.dismiss(ifOwnedBy: self)
            return
        }
        setupMouseDragMonitorIfNeeded()
        TerminalManager.shared.refreshAppearanceForEffectiveAppearance(of: self)
        syncProcessWindowSize(force: true)
    }

    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard !PurahWorkspaceStore.isTestingEnvironment else { return }
        TerminalManager.shared.refreshAppearanceForEffectiveAppearance(of: self)
    }

    /// Ensures the child PTY `TIOCSWINSZ` matches SwiftTerm's current grid dimensions.
    /// Prevents initial-layout or font-change mismatches where tools like `curl -#`
    /// read a stale `ws_col` wider than the terminal buffer and wrap every tick.
    public func syncProcessWindowSize(force: Bool = false) {
        let cols = terminal.cols
        let rows = terminal.rows
        guard cols > 0, rows > 0 else { return }
        guard force || cols != lastSyncedCols || rows != lastSyncedRows else { return }
        lastSyncedCols = cols
        lastSyncedRows = rows
        guard process.running else { return }
        sizeChanged(source: self, newCols: cols, newRows: rows)
    }

    private func setupMouseDragMonitorIfNeeded() {
        guard !PurahWorkspaceStore.isTestingEnvironment else { return }
        guard mouseMonitorToken == nil else { return }
        mouseMonitorToken = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleLocalDragEvent(event)
            }
            return event
        }
    }

    private func handleLocalDragEvent(_ event: NSEvent) {
        guard let win = window, event.window === win else { return }
        switch event.type {
        case .leftMouseDown:
            let localPoint = convert(event.locationInWindow, from: nil)
            let isInside = bounds.contains(localPoint)
            // SwiftTerm does not make itself first responder on click. The
            // drawer can be mounted without taking focus, so an explicit click
            // inside the terminal restores it without activating the app.
            if isInside, win.firstResponder !== self {
                win.makeFirstResponder(self)
            }
            isDragging = isInside
            stopAutoScroll()
        case .leftMouseDragged:
            guard isDragging else { return }
            let localPoint = convert(event.locationInWindow, from: nil)
            // In AppKit coordinates, y=0 is at bottom, bounds.height is at top
            if localPoint.y <= 14.0 {
                startAutoScroll(lines: 1)
            } else if localPoint.y >= bounds.height - 14.0 {
                startAutoScroll(lines: -1)
            } else {
                stopAutoScroll()
            }
        case .leftMouseUp:
            isDragging = false
            stopAutoScroll()
        default:
            break
        }
    }

    private func startAutoScroll(lines: Int) {
        if activeScrollLines == lines && autoScrollTimer != nil { return }
        stopAutoScroll()
        activeScrollLines = lines

        // 20Hz continuous scroll while mouse is held past the top or bottom viewport edge
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self, self.isDragging else { return }
                if lines > 0 {
                    self.scrollDown(lines: 1)
                } else {
                    self.scrollUp(lines: 1)
                }
                self.setNeedsDisplay(self.bounds)
            }
        }
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        activeScrollLines = nil
    }

    // MARK: - ⌘C / ⌘V / ⌘A / ⌘K / ⌘F / ⌘G / ⌘T / ⌘W / ⌘1–⌘5 / ⌘+ / ⌘- / ⌘0 / Tab Cycling
    open override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let chars = event.charactersIgnoringModifiers ?? ""
        let hasSelection = selectionActive || (getSelection()?.isEmpty == false)
        let hasPasteboardText = (NSPasteboard.general.string(forType: .string)?.isEmpty == false)
        guard let action = TerminalShortcutAction.resolve(
            characters: chars,
            modifiers: flags,
            hasSelection: hasSelection,
            hasPasteboardText: hasPasteboardText,
            isSearchPresented: TerminalManager.shared.isSearchPresented
        ) else {
            return super.performKeyEquivalent(with: event)
        }

        switch action {
        case .copy:
            copy(self)
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        case .paste:
            paste(self)
        case .selectAll:
            selectAll()
        case .clearScreen:
            TerminalManager.shared.clearScreen()
        case .openSearch:
            TerminalManager.shared.openSearch()
        case .nextSearchMatch:
            TerminalManager.shared.nextSearchMatch()
        case .previousSearchMatch:
            TerminalManager.shared.previousSearchMatch()
        case .newTab:
            _ = TerminalManager.shared.createNewTab()
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        case .closeTab:
            TerminalManager.shared.closeActiveTab()
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        case .selectTab(let index):
            TerminalManager.shared.selectTab(atIndex: index)
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        case .nextTab:
            TerminalManager.shared.selectNextTab()
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        case .previousTab:
            TerminalManager.shared.selectPreviousTab()
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        case .increaseFontSize:
            TerminalManager.shared.adjustActiveFontSize(by: 0.5)
        case .decreaseFontSize:
            TerminalManager.shared.adjustActiveFontSize(by: -0.5)
        case .resetFontSize:
            TerminalManager.shared.resetActiveFontSize()
        }
        return true
    }

    // MARK: - Themed Context Menu
    open override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    public func contextMenuEntries() -> [PurahDropdownEntry] {
        let selected = getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSelection = selectionActive || (selected?.isEmpty == false)
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "terminal-copy",
                title: "contextMenu.terminal.copy".localized,
                systemImage: "doc.on.doc",
                isDisabled: !hasSelection,
                showsCheckmark: false,
                action: { [weak self] in self?.copyAction() }
            )),
            .item(PurahDropdownItem(
                id: "terminal-paste",
                title: "contextMenu.terminal.paste".localized,
                systemImage: "doc.on.clipboard",
                showsCheckmark: false,
                action: { [weak self] in self?.pasteAction() }
            ))
        ]
        if let selected, !selected.isEmpty,
           let store = TerminalManager.shared.workspaceStore,
           let sendTo = PurahHandoffRouter.sendToSubmenuEntry(
               for: .text(selected, sourcePluginId: "terminal"),
               store: store
           ) {
            entries.append(sendTo)
        }
        entries.append(.separator("terminal-edit-sep"))
        entries.append(.item(PurahDropdownItem(
            id: "terminal-find",
            title: "terminal.search.help".localized,
            systemImage: "magnifyingglass",
            showsCheckmark: false,
            action: { TerminalManager.shared.openSearch() }
        )))
        if let cwd = TerminalManager.shared.activeTabCurrentDirectory, !cwd.isEmpty {
            entries.append(.item(PurahDropdownItem(
                id: "terminal-copy-cwd",
                title: UtilityPodCopy.text("terminal.context.copyPath", "Copy Working Directory"),
                systemImage: "folder",
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cwd, forType: .string)
                    TerminalManager.shared.workspaceStore?.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                }
            )))
            entries.append(.item(PurahDropdownItem(
                id: "terminal-reveal-cwd",
                title: UtilityPodCopy.text("terminal.context.revealFinder", "Open Folder in Finder"),
                systemImage: "arrow.up.forward.app",
                showsCheckmark: false,
                action: {
                    NSWorkspace.shared.open(URL(fileURLWithPath: cwd))
                }
            )))
        }
        entries.append(.item(PurahDropdownItem(
            id: "terminal-select-all",
            title: "contextMenu.terminal.selectAll".localized,
            systemImage: "selection.pin.in.out",
            showsCheckmark: false,
            action: { [weak self] in self?.selectAllAction() }
        )))
        entries.append(.item(PurahDropdownItem(
            id: "terminal-clear",
            title: "contextMenu.terminal.clearBuffer".localized,
            systemImage: "trash",
            showsCheckmark: false,
            action: { [weak self] in self?.clearBufferAction() }
        )))
        return entries
    }

    open override func rightMouseDown(with event: NSEvent) {
        let screenPoint = window?.convertPoint(toScreen: event.locationInWindow)
            ?? NSEvent.mouseLocation
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        PurahContextMenuController.shared.show(
            entries: contextMenuEntries(),
            at: screenPoint,
            store: TerminalManager.shared.workspaceStore,
            colorScheme: isDark ? .dark : .light,
            ownerView: self
        )
    }

    @objc private func copyAction() {
        copy(self)
    }

    @objc private func pasteAction() {
        paste(self)
    }

    @objc private func selectAllAction() {
        selectAll()
    }

    @objc private func clearBufferAction() {
        TerminalManager.shared.clearScreen()
    }
}

// MARK: - Terminal Keyboard Shortcut Resolution
public enum TerminalShortcutAction: Equatable, Sendable {
    case copy
    case paste
    case selectAll
    case clearScreen
    case openSearch
    case nextSearchMatch
    case previousSearchMatch
    case newTab
    case closeTab
    case selectTab(Int)
    case nextTab
    case previousTab
    case increaseFontSize
    case decreaseFontSize
    case resetFontSize

    public static func resolve(
        characters: String,
        modifiers: NSEvent.ModifierFlags,
        hasSelection: Bool = false,
        hasPasteboardText: Bool = false,
        isSearchPresented: Bool = false
    ) -> TerminalShortcutAction? {
        let lower = characters.lowercased()
        let flags = modifiers.intersection([.command, .control, .option, .shift])

        if flags == .command {
            switch lower {
            case "c": return hasSelection ? .copy : nil
            case "v": return hasPasteboardText ? .paste : nil
            case "a": return .selectAll
            case "k": return .clearScreen
            case "f": return .openSearch
            case "g": return isSearchPresented ? .nextSearchMatch : nil
            case "t": return .newTab
            case "w": return .closeTab
            case "+", "=": return .increaseFontSize
            case "-": return .decreaseFontSize
            case "0": return .resetFontSize
            case "1", "2", "3", "4", "5":
                if let digit = Int(lower) {
                    return .selectTab(digit - 1)
                }
            default:
                break
            }
        }

        if flags == [.command, .shift] {
            switch lower {
            case "]": return .nextTab
            case "[": return .previousTab
            case "g": return isSearchPresented ? .previousSearchMatch : nil
            case "+", "=": return .increaseFontSize
            default:
                break
            }
        }

        if flags == .control && characters == "\t" {
            return .nextTab
        }
        if flags == [.control, .shift] && (characters == "\t" || characters == "\u{19}") {
            return .previousTab
        }

        return nil
    }
}

// MARK: - Curated Dark & Light Terminal Color Schemes
public enum TerminalColorSchemePalette {
    public struct Spec {
        public let foreground: NSColor
        public let caret: NSColor
        public let selectionBackground: NSColor
        public let ansi16: [SwiftTerm.Color]
    }

    public static func spec(for pack: PurahThemePack, isDark: Bool) -> Spec {
        let terminal = pack.resolvedVariant(forDark: isDark).terminal
        let normalized = terminal.normalizedANSI16(fallback: isDark ? BuiltInThemePacks.defaultDarkTerminal : BuiltInThemePacks.defaultLightTerminal)
        func nsColor(_ hex: String) -> NSColor {
            let components = HexColor.parse(hex) ?? HexColor.Components(red: 0, green: 0, blue: 0, alpha: 1)
            return NSColor(srgbRed: components.red, green: components.green, blue: components.blue, alpha: components.alpha)
        }
        return Spec(
            foreground: nsColor(terminal.foregroundHex),
            caret: nsColor(terminal.caretHex),
            selectionBackground: nsColor(terminal.selectionHex),
            ansi16: normalized.map { hex in
                let components = HexColor.parse(hex) ?? HexColor.Components(red: 0, green: 0, blue: 0, alpha: 1)
                return SwiftTerm.Color(
                    red: UInt16((components.red * 255.0).rounded()) * 257,
                    green: UInt16((components.green * 255.0).rounded()) * 257,
                    blue: UInt16((components.blue * 255.0).rounded()) * 257
                )
            }
        )
    }

    @MainActor
    public static func spec(isDark: Bool) -> Spec {
        spec(for: ThemeManager.shared.activeThemePack, isDark: isDark)
    }
}

// MARK: - Terminal Buffer Search Match
public struct TerminalSearchMatch: Equatable, Sendable {
    public let lineIndex: Int
    public let column: Int
    public let lineText: String

    public init(lineIndex: Int, column: Int, lineText: String) {
        self.lineIndex = lineIndex
        self.column = column
        self.lineText = lineText
    }
}

// MARK: - Terminal Tab Session Model
public struct TerminalTabSession: Identifiable {
    public let id: String
    public let tabNumber: Int
    public var defaultTitle: String
    public var title: String
    public var currentDirectory: String?
    public var currentDirectoryName: String?
    public var customTitle: String?
    public let terminalView: PurahTerminalView
    public var isRunning: Bool

    public var displayTitle: String {
        if !title.isEmpty {
            return title
        }
        if let dir = currentDirectoryName, !dir.isEmpty {
            return dir
        }
        if let custom = customTitle, !custom.isEmpty {
            return custom
        }
        return defaultTitle
    }

    public init(
        id: String = UUID().uuidString,
        tabNumber: Int = 1,
        title: String,
        terminalView: PurahTerminalView,
        isRunning: Bool = false,
        currentDirectory: String? = nil,
        currentDirectoryName: String? = nil,
        customTitle: String? = nil
    ) {
        self.id = id
        self.tabNumber = tabNumber
        self.defaultTitle = title
        self.title = title
        self.terminalView = terminalView
        self.isRunning = isRunning
        self.currentDirectory = currentDirectory
        self.currentDirectoryName = currentDirectoryName
        self.customTitle = customTitle
    }
}

// MARK: - Terminal Manager (Persistent Shell Controller)
@MainActor
public final class TerminalManager: ObservableObject {
    public static let shared = TerminalManager()
    public static let maxTabsCount: Int = 5
    public static let defaultScrollbackLines: Int = 5000
    public static let minimumScrollbackLines: Int = 500
    public static let maximumScrollbackLines: Int = 50_000

    @Published public private(set) var tabs: [TerminalTabSession] = []
    @Published public var activeTabId: String = ""
    @Published public var isProcessRunning: Bool = false
    @Published public var isForegroundCommandRunning: Bool = false
    @Published public var terminalTitle: String = "Terminal"
    @Published public var shellName: String = "zsh"
    @Published public var scrollbackLines: Int = TerminalManager.defaultScrollbackLines {
        didSet {
            let clamped = Self.clampedScrollbackLines(scrollbackLines)
            if scrollbackLines != clamped {
                scrollbackLines = clamped
                return
            }
            for tab in tabs {
                tab.terminalView.getTerminal().options.scrollback = clamped
            }
        }
    }

    // In-drawer buffer search state (`⌘F`)
    @Published public var isSearchPresented: Bool = false
    @Published public var searchQuery: String = ""
    @Published public private(set) var searchMatches: [TerminalSearchMatch] = []
    @Published public private(set) var activeSearchMatchIndex: Int = 0
    @Published public var searchFocusNonce: Int = 0
    private var lastSearchTotalLines: Int = 0

    public static func clampedScrollbackLines(_ value: Int) -> Int {
        min(max(value, minimumScrollbackLines), maximumScrollbackLines)
    }

    /// Stable container returned to SwiftUI that never gets deallocated during drawer close/open
    public let containerView: StableTerminalContainerView = {
        let v = StableTerminalContainerView(frame: .zero)
        v.autoresizingMask = [.width, .height]
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.clear.cgColor
        return v
    }()

    public var terminalView: PurahTerminalView? {
        if let active = tabs.first(where: { $0.id == activeTabId }) {
            return active.terminalView
        }
        return tabs.first?.terminalView
    }

    public var activeTabCurrentDirectory: String? {
        tabs.first(where: { $0.id == activeTabId })?.currentDirectory
            ?? tabs.first?.currentDirectory
    }

    private weak var currentDelegate: LocalProcessTerminalViewDelegate?
    private var lastAppliedFontFamily: String = ""
    private var lastAppliedFontSize: CGFloat = 0
    private var cachedResolvedFont: NSFont?
    private var lastAppliedPalette: ThemePalette = ThemePalette.palette(for: .native)
    private var lastAppliedThemeKeyByView: [ObjectIdentifier: String] = [:]
    public weak var workspaceStore: PurahWorkspaceStore?
    private var recycledViews: [PurahTerminalView] = []
    /// FIFO queue for handoff payloads delivered before the terminal view has mounted
    /// and started its shell (cold start). Flushed automatically on attach/start.
    public private(set) var pendingHandoffCommands: [String] = []
    /// Optional delivery intercept for deterministic unit tests without spawning a PTY.
    public var handoffDeliveryHandler: ((String) -> Void)?

    public init() {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        self.shellName = URL(fileURLWithPath: shell).lastPathComponent
    }

    private var canDeliverHandoffImmediately: Bool {
        guard terminalView != nil else { return false }
        return isProcessRunning || PurahWorkspaceStore.isTestingEnvironment
    }

    private func deliverHandoffCommand(_ command: String, to view: PurahTerminalView) {
        if let handler = handoffDeliveryHandler {
            handler(command)
            return
        }
        if view.process.running || !PurahWorkspaceStore.isTestingEnvironment {
            view.send(txt: command)
        }
    }

    /// Sends a formatted handoff payload immediately if the terminal view is mounted and
    /// ready, or enqueues it to be flushed in FIFO order as soon as the terminal attaches.
    public func sendOrEnqueueHandoff(_ text: String) {
        guard !text.isEmpty else { return }
        if canDeliverHandoffImmediately, let view = terminalView {
            deliverHandoffCommand(text, to: view)
        } else {
            pendingHandoffCommands.append(text)
        }
    }

    /// Flushes any queued cold-start handoff payloads once the active terminal view is ready.
    public func flushPendingHandoffCommands() {
        guard !pendingHandoffCommands.isEmpty,
              canDeliverHandoffImmediately,
              let view = terminalView else {
            return
        }
        let queued = pendingHandoffCommands
        pendingHandoffCommands.removeAll()
        for command in queued {
            deliverHandoffCommand(command, to: view)
        }
    }

    /// Drops any queued handoff commands (used for test teardown / explicit reset).
    public func clearPendingHandoffCommands() {
        pendingHandoffCommands.removeAll()
    }

    @discardableResult
    public func createNewTab(focus: Bool = true) -> String {
        guard tabs.count < Self.maxTabsCount else {
            return activeTabId
        }

        let fallbackFrame = PurahWorkspaceStore.isTestingEnvironment
            ? CGRect(x: 0, y: 0, width: 120, height: 80)
            : CGRect(x: 0, y: 0, width: 500, height: 360)
        let initialFrame = containerView.bounds.size.width >= 10
            ? containerView.bounds
            : fallbackFrame

        let view: PurahTerminalView
        if let recycled = recycledViews.popLast() {
            view = recycled
            view.frame = initialFrame
        } else if PurahWorkspaceStore.isTestingEnvironment, let existing = tabs.first?.terminalView {
            view = existing
        } else {
            view = PurahTerminalView(frame: initialFrame)
            view.autoresizingMask = [.width, .height]
        }
        view.processDelegate = currentDelegate
        applyAppearanceSettings(
            to: view,
            fontFamily: lastAppliedFontFamily.isEmpty ? "Auto (Nerd Font)" : lastAppliedFontFamily,
            fontSize: lastAppliedFontSize > 0 ? lastAppliedFontSize : 11.5,
            palette: lastAppliedPalette
        )

        let usedNumbers = Set(tabs.map(\.tabNumber))
        let nextNumber = (1...Self.maxTabsCount).first(where: { !usedNumbers.contains($0) }) ?? (tabs.count + 1)
        let tabTitle = "\(shellName) \(nextNumber)"
        let newTab = TerminalTabSession(
            id: UUID().uuidString,
            tabNumber: nextNumber,
            title: tabTitle,
            terminalView: view,
            isRunning: false
        )

        tabs.append(newTab)
        selectTab(id: newTab.id, focus: focus)

        if !PurahWorkspaceStore.isTestingEnvironment {
            startShellProcess(for: newTab.id)
        }

        return newTab.id
    }

    public func closeTab(id: String) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = tabs.remove(at: idx)
        let stillReferenced = tabs.contains(where: { $0.terminalView === removed.terminalView })
        if !stillReferenced {
            removed.terminalView.terminate()
            removed.terminalView.removeFromSuperview()
            if PurahWorkspaceStore.isTestingEnvironment && recycledViews.count < 2 {
                recycledViews.append(removed.terminalView)
            }
        }

        if tabs.isEmpty {
            isProcessRunning = false
            activeTabId = ""
            createNewTab()
        } else if activeTabId == id {
            let nextIdx = min(idx, tabs.count - 1)
            selectTab(id: tabs[nextIdx].id)
        }
    }

    public func selectTab(id: String, focus: Bool = true) {
        guard let targetTab = tabs.first(where: { $0.id == id }) else { return }
        activeTabId = id
        isProcessRunning = targetTab.isRunning

        for sub in containerView.subviews where sub !== targetTab.terminalView {
            sub.removeFromSuperview()
        }

        if targetTab.terminalView.superview !== containerView {
            let initialFrame = containerView.bounds.size.width >= 10
                ? containerView.bounds.insetBy(dx: 4.0, dy: 4.0)
                : CGRect(x: 0, y: 0, width: 500, height: 360)
            targetTab.terminalView.frame = initialFrame
            containerView.addSubview(targetTab.terminalView)
        }
        targetTab.terminalView.needsDisplay = true
        if focus {
            focusTerminal()
        }
        if isSearchPresented && !searchQuery.isEmpty {
            updateSearchQuery(searchQuery)
        }
        flushPendingHandoffCommands()
    }

    public func closeActiveTab() {
        guard !activeTabId.isEmpty else { return }
        closeTab(id: activeTabId)
    }

    public func selectTab(atIndex index: Int, focus: Bool = true) {
        guard tabs.indices.contains(index) else { return }
        selectTab(id: tabs[index].id, focus: focus)
    }

    public func selectNextTab(focus: Bool = true) {
        guard tabs.count > 1,
              let idx = tabs.firstIndex(where: { $0.id == activeTabId }) else { return }
        let nextIdx = (idx + 1) % tabs.count
        selectTab(id: tabs[nextIdx].id, focus: focus)
    }

    public func selectPreviousTab(focus: Bool = true) {
        guard tabs.count > 1,
              let idx = tabs.firstIndex(where: { $0.id == activeTabId }) else { return }
        let prevIdx = (idx - 1 + tabs.count) % tabs.count
        selectTab(id: tabs[prevIdx].id, focus: focus)
    }

    public func adjustActiveFontSize(by delta: Double) {
        let newSize: Double
        if let plugin = PluginRegistry.shared.plugin(for: "terminal") as? TerminalPlugin {
            newSize = plugin.state.adjustFontSize(by: delta)
        } else {
            let base = lastAppliedFontSize > 0 ? Double(lastAppliedFontSize) : TerminalPluginState.defaultFontSize
            let stepped = ((base + delta) * 2.0).rounded() / 2.0
            newSize = min(max(stepped, TerminalPluginState.fontSizeRange.lowerBound), TerminalPluginState.fontSizeRange.upperBound)
        }
        applyFontSizeLive(CGFloat(newSize))
    }

    public func resetActiveFontSize() {
        let newSize: Double
        if let plugin = PluginRegistry.shared.plugin(for: "terminal") as? TerminalPlugin {
            newSize = plugin.state.resetFontSize()
        } else {
            newSize = TerminalPluginState.defaultFontSize
        }
        applyFontSizeLive(CGFloat(newSize))
    }

    private func applyFontSizeLive(_ fontSize: CGFloat) {
        let family = lastAppliedFontFamily.isEmpty ? "Auto (Nerd Font)" : lastAppliedFontFamily
        for tab in tabs {
            applyAppearanceSettings(
                to: tab.terminalView,
                fontFamily: family,
                fontSize: fontSize,
                palette: lastAppliedPalette
            )
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        workspaceStore?.onToast?(String(format: "%.1f pt", Double(fontSize)), "textformat.size")
    }

    // MARK: - OSC 7 Live Directory & Window Title Updates

    /// Parses an OSC 7 directory payload (`file://host/Users/me/My%20Repo` or raw `/path`)
    /// into a normalized filesystem path and a compact display label (`~`, `/`, or basename).
    public nonisolated static func parseOSC7Directory(
        _ raw: String?,
        homeDirectory: String = NSHomeDirectory()
    ) -> (path: String, displayName: String)? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let resolvedPath: String
        if let url = URL(string: trimmed), url.isFileURL {
            resolvedPath = url.path
        } else if trimmed.hasPrefix("file://") {
            let afterScheme = String(trimmed.dropFirst("file://".count))
            if let slashIdx = afterScheme.firstIndex(of: "/") {
                let rawPath = String(afterScheme[slashIdx...])
                resolvedPath = rawPath.removingPercentEncoding ?? rawPath
            } else {
                return nil
            }
        } else if trimmed.hasPrefix("/") {
            resolvedPath = trimmed.removingPercentEncoding ?? trimmed
        } else {
            return nil
        }

        let normalized = URL(fileURLWithPath: resolvedPath).standardizedFileURL.path
        let normalizedHome = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
        let displayName: String
        if normalized == normalizedHome {
            displayName = "~"
        } else if normalized == "/" {
            displayName = "/"
        } else {
            let last = URL(fileURLWithPath: normalized).lastPathComponent
            displayName = last.isEmpty ? normalized : last
        }
        return (path: normalized, displayName: displayName)
    }

    public func updateCurrentDirectory(_ rawDirectory: String?, for source: TerminalView) {
        guard let parsed = Self.parseOSC7Directory(rawDirectory) else { return }
        guard let idx = tabs.firstIndex(where: { $0.terminalView === source }) else { return }
        tabs[idx].currentDirectory = parsed.path
        tabs[idx].currentDirectoryName = parsed.displayName
        tabs[idx].title = parsed.displayName
        if tabs[idx].id == activeTabId {
            terminalTitle = parsed.displayName
        }
    }

    public func updateTerminalTitle(_ rawTitle: String, for source: TerminalView) {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = tabs.firstIndex(where: { $0.terminalView === source }) {
            tabs[idx].customTitle = trimmed.isEmpty ? nil : trimmed
            if !trimmed.isEmpty {
                tabs[idx].title = trimmed
            } else {
                tabs[idx].title = tabs[idx].currentDirectoryName ?? tabs[idx].defaultTitle
            }
            if tabs[idx].id == activeTabId {
                terminalTitle = tabs[idx].title
            }
        } else if !trimmed.isEmpty {
            terminalTitle = trimmed
        }
    }

    // MARK: - In-Drawer Buffer Search (`⌘F`)

    public nonisolated static func findMatches(query: String, in bufferText: String) -> [TerminalSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !bufferText.isEmpty else { return [] }
        let lines = bufferText.components(separatedBy: .newlines)
        var results: [TerminalSearchMatch] = []
        for (lineIdx, line) in lines.enumerated() {
            var searchStart = line.startIndex
            while searchStart < line.endIndex,
                  let range = line.range(of: trimmed, options: [.caseInsensitive], range: searchStart..<line.endIndex) {
                let col = line.distance(from: line.startIndex, to: range.lowerBound)
                results.append(TerminalSearchMatch(
                    lineIndex: lineIdx,
                    column: col,
                    lineText: line.trimmingCharacters(in: .whitespaces)
                ))
                searchStart = range.upperBound
            }
        }
        return results
    }

    public func openSearch() {
        isSearchPresented = true
        searchFocusNonce &+= 1
        if !searchQuery.isEmpty {
            updateSearchQuery(searchQuery)
        }
    }

    public func closeSearch() {
        isSearchPresented = false
        searchQuery = ""
        searchMatches = []
        activeSearchMatchIndex = 0
        focusTerminal()
    }

    public func updateSearchQuery(_ query: String, bufferOverride: String? = nil) {
        searchQuery = query
        let buffer = bufferOverride ?? terminalBufferText() ?? ""
        lastSearchTotalLines = max(buffer.components(separatedBy: .newlines).count, 1)
        let matches = Self.findMatches(query: query, in: buffer)
        searchMatches = matches
        // Land on the newest match (closest to the active prompt) first.
        activeSearchMatchIndex = matches.isEmpty ? 0 : (matches.count - 1)
        scrollToActiveSearchMatch()
    }

    public func nextSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        activeSearchMatchIndex = (activeSearchMatchIndex + 1) % searchMatches.count
        scrollToActiveSearchMatch()
    }

    public func previousSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        activeSearchMatchIndex = (activeSearchMatchIndex - 1 + searchMatches.count) % searchMatches.count
        scrollToActiveSearchMatch()
    }

    private func scrollToActiveSearchMatch() {
        guard searchMatches.indices.contains(activeSearchMatchIndex),
              let view = terminalView else { return }
        let match = searchMatches[activeSearchMatchIndex]
        let denom = max(Double(lastSearchTotalLines - 1), 1.0)
        let fraction = min(max(Double(match.lineIndex) / denom, 0.0), 1.0)
        view.scroll(toPosition: fraction)
    }

    public static func shellEscapedPath(_ path: String) -> String {
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    /// Sends `cd '<Finder path>'` to the active terminal tab.
    ///
    /// Guards against injecting raw `cd` text into an active foreground program
    /// (such as `vim`, `ssh`, or `python`) when shell integration reports a
    /// command is running, unless `force` is explicitly set.
    @discardableResult
    public func cdToFrontmostFinderDirectory(force: Bool = false) -> String? {
        if !force && isForegroundCommandRunning {
            workspaceStore?.onCapacityWarningToast?("terminal.cdBlockedWhileBusy".localized)
            return nil
        }

        if tabs.isEmpty {
            createNewTab()
        }

        var resolvedPath: String? = nil
        if !PurahWorkspaceStore.isTestingEnvironment {
            let scriptSource = "tell application \"Finder\" to if (count of Finder windows) > 0 then get POSIX path of (target of front Finder window as alias)"
            if let script = NSAppleScript(source: scriptSource) {
                var errorDict: NSDictionary?
                let descriptor = script.executeAndReturnError(&errorDict)
                if errorDict == nil, let path = descriptor.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                    resolvedPath = path
                }
            }
        }

        let targetPath = resolvedPath ?? NSHomeDirectory()
        guard !targetPath.isEmpty else { return nil }

        let command = "cd \(Self.shellEscapedPath(targetPath))\n"
        terminalView?.send(txt: command)
        let folderName = URL(fileURLWithPath: targetPath).lastPathComponent
        let label = folderName.isEmpty ? targetPath : folderName
        workspaceStore?.onToast?("cd → \(label)", "folder")
        return targetPath
    }

    public func ensureTerminalView(
        delegate: LocalProcessTerminalViewDelegate,
        fontFamily: String,
        fontSize: CGFloat,
        palette: ThemePalette,
        isDark: Bool? = nil,
        scrollbackLines: Int? = nil
    ) {
        self.currentDelegate = delegate
        self.lastAppliedPalette = palette
        if let scrollbackLines {
            self.scrollbackLines = Self.clampedScrollbackLines(scrollbackLines)
        }

        if tabs.isEmpty {
            createNewTab(focus: false)
        }

        if let active = terminalView {
            active.processDelegate = delegate
            applyAppearanceSettings(
                to: active,
                fontFamily: fontFamily,
                fontSize: fontSize,
                palette: palette,
                isDark: isDark
            )
            if active.superview !== containerView {
                containerView.addSubview(active)
                containerView.syncChildTerminalFrames()
            }
            flushPendingHandoffCommands()
        }
    }

    public func startShellProcess(for tabId: String? = nil) {
        let targetId = tabId ?? activeTabId
        guard let idx = tabs.firstIndex(where: { $0.id == targetId }) else { return }
        guard !tabs[idx].isRunning else {
            if targetId == activeTabId {
                isProcessRunning = true
            }
            return
        }

        let view = tabs[idx].terminalView
        // Sync the view frame with container bounds BEFORE forkpty so the shell
        // receives the real drawer column width rather than the 500x360 fallback.
        if containerView.bounds.size.width >= 10, containerView.bounds.size.height >= 10 {
            let targetFrame = containerView.bounds.insetBy(dx: 4.0, dy: 4.0)
            if view.frame != targetFrame {
                view.frame = targetFrame
            }
        }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        self.shellName = URL(fileURLWithPath: shell).lastPathComponent

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["LC_ALL"] = env["LC_ALL"] ?? "en_US.UTF-8"
        env["PURAH_TERMINAL"] = "1"
        env.removeValue(forKey: "TERM_PROGRAM")

        // Hand Zsh, Bash, or Fish its managed integration hooks and loopback endpoint.
        TerminalShellIntegration.prepare(environment: &env, shellPath: shell)

        // `???` reads the screen, because the shell cannot: the shell has the command
        // line and the exit status, and the reason it failed was printed to the
        // terminal. The buffer keeps the scrollback, so a long build log does
        // not push the error line out of reach.
        TerminalShellIntegration.terminalTail = { [weak self] in
            await MainActor.run { self?.terminalBufferText() }
        }

        let launch = TerminalShellIntegration.launchConfiguration(for: shell, environment: env)
        let envArray = env.map { "\($0.key)=\($0.value)" }

        view.startProcess(
            executable: shell,
            args: launch.args,
            environment: envArray,
            execName: launch.execName
        )
        tabs[idx].isRunning = true
        if targetId == activeTabId {
            isProcessRunning = true
            flushPendingHandoffCommands()
        }
        // Push one deferred TIOCSWINSZ after SwiftUI/AppKit settles the drawer layout.
        DispatchQueue.main.async { [weak view, weak containerView] in
            containerView?.syncChildTerminalFrames()
            view?.syncProcessWindowSize(force: true)
        }
    }

    public func stopProcess() {
        for tab in tabs {
            tab.terminalView.terminate()
            tab.terminalView.removeFromSuperview()
            if PurahWorkspaceStore.isTestingEnvironment && !recycledViews.contains(where: { $0 === tab.terminalView }) && recycledViews.count < 2 {
                recycledViews.append(tab.terminalView)
            }
        }
        tabs.removeAll()
        activeTabId = ""
        isProcessRunning = false
        terminalTitle = "Terminal"
    }

    public func restartShell(fontFamily: String, fontSize: CGFloat, palette: ThemePalette) {
        if let idx = tabs.firstIndex(where: { $0.id == activeTabId }) {
            let oldTitle = tabs[idx].defaultTitle
            let oldNumber = tabs[idx].tabNumber
            let oldId = tabs[idx].id
            tabs[idx].terminalView.terminate()
            tabs[idx].terminalView.removeFromSuperview()

            let initialFrame = containerView.bounds.size.width >= 10
                ? containerView.bounds
                : CGRect(x: 0, y: 0, width: 500, height: 360)
            let view = recycledViews.popLast() ?? PurahTerminalView(frame: initialFrame)
            view.frame = initialFrame
            view.autoresizingMask = [.width, .height]
            view.processDelegate = currentDelegate
            applyAppearanceSettings(to: view, fontFamily: fontFamily, fontSize: fontSize, palette: palette, forceFontUpdate: true)
            tabs[idx] = TerminalTabSession(id: oldId, tabNumber: oldNumber, title: oldTitle, terminalView: view, isRunning: false)
            selectTab(id: oldId)
            startShellProcess(for: oldId)
        } else if let delegate = currentDelegate {
            ensureTerminalView(delegate: delegate, fontFamily: fontFamily, fontSize: fontSize, palette: palette)
            startShellProcess()
        }
    }

    public func refreshAppearanceForEffectiveAppearance(of view: LocalProcessTerminalView) {
        let resolvedDark = Self.resolveIsDark(for: view)
        applyAppearanceSettings(
            to: view,
            fontFamily: lastAppliedFontFamily.isEmpty ? "Auto (Nerd Font)" : lastAppliedFontFamily,
            fontSize: lastAppliedFontSize > 0 ? lastAppliedFontSize : 11.5,
            palette: ThemeManager.shared.palette,
            isDark: resolvedDark
        )
    }

    public static func resolveIsDark(for view: NSView? = nil) -> Bool {
        if let fixed = ThemeManager.shared.activeThemePack.fixedAppearanceMode {
            return fixed == .dark
        }
        let appearance = view?.effectiveAppearance
            ?? NSApp?.effectiveAppearance
            ?? NSAppearance.currentDrawing()
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    public func applyAppearanceSettings(
        to view: LocalProcessTerminalView,
        fontFamily: String,
        fontSize: CGFloat,
        palette: ThemePalette,
        forceFontUpdate: Bool = false,
        isDark: Bool? = nil
    ) {
        // 1. Resolve Font with Starship / Nerd Font cascade list
        if forceFontUpdate || lastAppliedFontFamily != fontFamily || lastAppliedFontSize != fontSize || cachedResolvedFont == nil {
            let font = TerminalFontManager.resolveFont(family: fontFamily, size: fontSize)
            cachedResolvedFont = font
            lastAppliedFontFamily = fontFamily
            lastAppliedFontSize = fontSize
        }
        if let font = cachedResolvedFont, view.font != font {
            view.font = font
            if let purahView = view as? PurahTerminalView {
                purahView.syncProcessWindowSize(force: true)
            }
        }
        lastAppliedPalette = palette

        // 2. Terminal Colors & Translucency
        // A terminal is a panel inside the drawer, not a terminal window: clear
        // background lets the card surface through, while foreground, caret,
        // selection and the 16-color ANSI table adapt cleanly to Dark vs Light.
        let resolvedIsDark = isDark ?? Self.resolveIsDark(for: view)
        let colorSpec = TerminalColorSchemePalette.spec(isDark: resolvedIsDark)
        view.nativeBackgroundColor = .clear
        view.nativeForegroundColor = colorSpec.foreground
        view.caretColor = colorSpec.caret
        view.selectedTextBackgroundColor = colorSpec.selectionBackground
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.isOpaque = false

        let themeKey = "\(ThemeManager.shared.activeThemePack.id)-\(resolvedIsDark)"
        let viewKey = ObjectIdentifier(view)
        if lastAppliedThemeKeyByView[viewKey] != themeKey {
            lastAppliedThemeKeyByView[viewKey] = themeKey
            view.installColors(colorSpec.ansi16)
        }

        // 3. Terminal Behavior Flags
        view.getTerminal().setCursorStyle(.blinkBlock)
        view.caretViewTracksFocus = false
        view.optionAsMetaKey = true
        view.allowMouseReporting = true
        view.useBrightColors = true
        view.getTerminal().options.scrollback = Self.clampedScrollbackLines(scrollbackLines)
    }

    /// The terminal's scrollback as text, newest last. `nil` when no shell has
    /// been started yet, which is also when there is nothing to explain.
    private func terminalBufferText() -> String? {
        guard let data = terminalView?.getTerminal().getBufferAsData() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Returns bounded, credential-scrubbed recent terminal scrollback lines for
    /// on-demand AI workspace context and deep search.
    public func recentSanitizedBufferText(maxLines: Int = 30, maxChars: Int = 2_400) -> String? {
        guard let raw = terminalBufferText(),
              let scrubbed = CommandSuggestionPrompt.sanitizedRecentOutput(raw) else {
            return nil
        }
        let lineLimit = max(1, maxLines)
        let charLimit = max(1, maxChars)
        let lines = scrubbed
            .components(separatedBy: .newlines)
            .suffix(lineLimit)
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return nil }
        if joined.count > charLimit {
            return String(joined.suffix(charLimit))
        }
        return joined
    }

    public func markProcessTerminated(for source: TerminalView) {        if let idx = tabs.firstIndex(where: { $0.terminalView === source }) {
            tabs[idx].isRunning = false
            if tabs[idx].id == activeTabId {
                isProcessRunning = false
            }
        } else {
            isProcessRunning = false
        }
    }

    public func focusTerminal() {
        guard let view = terminalView else { return }
        guard let window = containerView.window ?? view.window else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if !window.isKeyWindow {
            window.makeKey()
        }
        if window.firstResponder !== view {
            window.makeFirstResponder(view)
        }
    }

    public func sendInterrupt() {
        guard let view = terminalView else { return }
        view.send(txt: "\u{03}") // Ctrl+C
    }

    /// Types `?? ` into the active shell.
    ///
    /// The drawer footer advertises the feature; clicking that advert should
    /// land the person at the prompt with the mode already entered, rather than
    /// asking them to remember two question marks.
    public func beginNaturalLanguageCommand() {
        guard let view = terminalView, isProcessRunning else { return }
        focusTerminal()
        view.send(txt: "?? ")
    }

    /// Stages a suggested command onto the active shell's input line without
    /// appending a newline, so the user can inspect and press Return.
    public func stageCommandOnPrompt(_ command: String) {
        let singleLine = command
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return }
        if isProcessRunning && !PurahWorkspaceStore.isTestingEnvironment {
            focusTerminal()
        }
        sendOrEnqueueHandoff(singleLine)
    }

    public func sendEOF() {
        guard let view = terminalView else { return }
        view.send(txt: "\u{04}") // Ctrl+D
    }

    public func clearScreen() {
        guard let view = terminalView else { return }
        view.send(txt: "\u{0c}") // Ctrl+L
    }
}

// MARK: - SwiftTerm Delegate Coordinator Bridge
public final class TerminalManagerCoordinator: NSObject, LocalProcessTerminalViewDelegate, @unchecked Sendable {
    public override init() {
        super.init()
    }

    public func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        // SwiftTerm automatically reflows terminal grid and notifies child process via SIGWINCH
    }

    public func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        Task { @MainActor in
            TerminalManager.shared.updateTerminalTitle(title, for: source)
        }
    }

    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        Task { @MainActor in
            TerminalManager.shared.updateCurrentDirectory(directory, for: source)
        }
    }

    public func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            TerminalManager.shared.markProcessTerminated(for: source)
        }
    }
}

// MARK: - SwiftTerm Representable Bridge for SwiftUI
public struct SwiftTermRepresentable: NSViewRepresentable {
    public let fontFamily: String
    public let fontSize: Double
    public let scrollbackLines: Int
    public let palette: ThemePalette
    public let isDark: Bool?
    public let store: PurahWorkspaceStore?

    public init(
        fontFamily: String,
        fontSize: Double,
        scrollbackLines: Int = TerminalManager.defaultScrollbackLines,
        palette: ThemePalette,
        isDark: Bool? = nil,
        store: PurahWorkspaceStore? = nil
    ) {
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.scrollbackLines = scrollbackLines
        self.palette = palette
        self.isDark = isDark
        self.store = store
    }

    public func makeCoordinator() -> TerminalManagerCoordinator {
        TerminalManagerCoordinator()
    }

    public func makeNSView(context: Context) -> NSView {
        let manager = TerminalManager.shared
        if let store { manager.workspaceStore = store }
        manager.ensureTerminalView(
            delegate: context.coordinator,
            fontFamily: fontFamily,
            fontSize: CGFloat(fontSize),
            palette: palette,
            isDark: isDark,
            scrollbackLines: scrollbackLines
        )
        if !manager.isProcessRunning {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                if !manager.isProcessRunning {
                    manager.startShellProcess()
                }
            }
        }
        return manager.containerView
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        let manager = TerminalManager.shared
        if let store { manager.workspaceStore = store }
        manager.ensureTerminalView(
            delegate: context.coordinator,
            fontFamily: fontFamily,
            fontSize: CGFloat(fontSize),
            palette: palette,
            isDark: isDark,
            scrollbackLines: scrollbackLines
        )
    }
}
