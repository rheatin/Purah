// Sources/PurahUI/Plugins/States/TerminalPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import Combine
import PurahCore

@Observable
@MainActor
public final class TerminalPluginState: Sendable {
    public var fontFamily: String
    public var fontSize: Double
    public var scrollbackLines: Int
    public let storage: any PurahPluginStorage
    @ObservationIgnored public weak var boundStore: PurahWorkspaceStore?
    @ObservationIgnored private var processRunningCancellable: AnyCancellable?

    public var shellName: String {
        TerminalManager.shared.shellName
    }

    public var isProcessRunning: Bool {
        TerminalManager.shared.isProcessRunning
    }

    /// Whether a command is executing right now, as reported by the shell's
    /// `preexec`/`precmd` pair.
    public private(set) var isCommandRunning: Bool = false

    /// Structured result of the most recent completed command (command, exit code, duration).
    public private(set) var lastCommandCompletion: TerminalCommandCompletion?

    /// True when the latest unacknowledged background command exited with non-zero status.
    public private(set) var hasFailedCompletionAlert: Bool = false

    /// Called from the shell bridge; never a view.
    public func setCommandRunning(_ running: Bool) {
        guard isCommandRunning != running else { return }
        isCommandRunning = running
    }

    public func recordCompletion(_ completion: TerminalCommandCompletion, drawerIsClosed: Bool) {
        lastCommandCompletion = completion
        if drawerIsClosed {
            hasFailedCompletionAlert = !completion.isSuccess
        } else {
            hasFailedCompletionAlert = false
        }
    }

    public func clearCompletionAlertState() {
        hasFailedCompletionAlert = false
    }

    /// The size a fresh install starts at, and what the header's font menu
    /// resets to. Was written out twice; a reset button makes it three.
    public static let defaultFontSize: Double = 11.5
    public static let fontSizeRange: ClosedRange<Double> = 9.0...22.0
    public static let scrollbackPresets: [Int] = [2_000, 5_000, 10_000, 20_000]

    @discardableResult
    public func adjustFontSize(by delta: Double) -> Double {
        let stepped = ((fontSize + delta) * 2.0).rounded() / 2.0
        let clamped = min(max(stepped, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
        fontSize = clamped
        boundStore?._terminalFontSize = clamped
        save()
        return clamped
    }

    @discardableResult
    public func resetFontSize() -> Double {
        fontSize = Self.defaultFontSize
        boundStore?._terminalFontSize = Self.defaultFontSize
        save()
        return fontSize
    }

    public init(storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "terminal")) {
        self.storage = storage
        self.fontFamily = storage.string(forKey: "fontFamily") ?? "Auto (Nerd Font)"
        let savedSize = storage.double(forKey: "fontSize")
        self.fontSize = savedSize > 0 ? savedSize : Self.defaultFontSize
        let savedScrollback = storage.int(forKey: "scrollbackLines")
        self.scrollbackLines = savedScrollback > 0
            ? TerminalManager.clampedScrollbackLines(savedScrollback)
            : TerminalManager.defaultScrollbackLines
    }

    public func load() {
        if let font = storage.string(forKey: "fontFamily"), !font.isEmpty {
            self.fontFamily = font
        }
        let size = storage.double(forKey: "fontSize")
        if size > 0 {
            self.fontSize = size
        }
        let savedScrollback = storage.int(forKey: "scrollbackLines")
        if savedScrollback > 0 {
            self.scrollbackLines = TerminalManager.clampedScrollbackLines(savedScrollback)
        }
    }

    public func save() {
        storage.set(fontFamily, forKey: "fontFamily")
        storage.set(fontSize, forKey: "fontSize")
        storage.set(TerminalManager.clampedScrollbackLines(scrollbackLines), forKey: "scrollbackLines")
    }

    public func restartShell(palette: ThemePalette = ThemePalette.palette(for: .native)) {
        TerminalManager.shared.restartShell(
            fontFamily: fontFamily,
            fontSize: CGFloat(fontSize),
            palette: palette
        )
    }

    public func clearScreen() {
        TerminalManager.shared.clearScreen()
    }

    public func clearActiveTab() {
        clearScreen()
    }

    public func sendInterrupt() {
        TerminalManager.shared.sendInterrupt()
    }

    public func mount(store: PurahWorkspaceStore) {
        self.boundStore = store
        processRunningCancellable?.cancel()
        processRunningCancellable = TerminalManager.shared.$isProcessRunning
            .removeDuplicates()
            .sink { [weak self] isRunning in
                guard !isRunning else { return }
                MainActor.assumeIsolated {
                    self?.setCommandRunning(false)
                }
            }
        if !store._terminalFontFamily.isEmpty {
            self.fontFamily = store._terminalFontFamily
        }
        if store._terminalFontSize > 0 {
            self.fontSize = store._terminalFontSize
        }
    }

    public func unmount(store: PurahWorkspaceStore) {
        processRunningCancellable?.cancel()
        processRunningCancellable = nil
        isCommandRunning = false
        TerminalManager.shared.stopProcess()
        save()
        if boundStore === store {
            boundStore = nil
        }
    }
}
