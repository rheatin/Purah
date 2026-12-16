// Sources/PurahCore/Store/PurahWorkspaceStore+FullScreen.swift
import AppKit
import Foundation

extension PurahWorkspaceStore {
    public static let showInFullScreenSpacesDefaultsKey = "purah.showInFullScreenSpaces"

    public static let showInFullScreenSpacesDidChangeNotification = Notification.Name(
        "PurahShowInFullScreenSpacesDidChange"
    )

    /// Whether Purah's floating rails, HUD, context menus, and hover previews appear over macOS Full-Screen Spaces.
    /// Defaults to `true`. Persisted under `purah.showInFullScreenSpaces`.
    public var showInFullScreenSpaces: Bool {
        get {
            access(keyPath: \.showInFullScreenSpaces)
            guard userDefaults.object(forKey: Self.showInFullScreenSpacesDefaultsKey) != nil else {
                return true
            }
            return userDefaults.bool(forKey: Self.showInFullScreenSpacesDefaultsKey)
        }
        set {
            let previous = userDefaults.object(forKey: Self.showInFullScreenSpacesDefaultsKey) != nil
                ? userDefaults.bool(forKey: Self.showInFullScreenSpacesDefaultsKey)
                : true
            withMutation(keyPath: \.showInFullScreenSpaces) {
                userDefaults.set(newValue, forKey: Self.showInFullScreenSpacesDefaultsKey)
            }
            if previous != newValue {
                NotificationCenter.default.post(
                    name: Self.showInFullScreenSpacesDidChangeNotification,
                    object: self
                )
                onWindowsRebuildNeeded?()
            }
        }
    }

    /// Standard floating-panel collection behavior for all Purah overlay windows/panels.
    /// Dynamically includes `.fullScreenAuxiliary` when `showInFullScreenSpaces` is enabled.
    public static func overlayCollectionBehavior(showInFullScreenSpaces: Bool) -> NSWindow.CollectionBehavior {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if showInFullScreenSpaces {
            behavior.insert(.fullScreenAuxiliary)
        }
        return behavior
    }

    public var overlayCollectionBehavior: NSWindow.CollectionBehavior {
        Self.overlayCollectionBehavior(showInFullScreenSpaces: showInFullScreenSpaces)
    }
}
