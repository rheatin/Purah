// Sources/PurahCore/Models/DisplayTargetMode.swift
import AppKit
import CoreGraphics
import Foundation

/// Pure, testable snapshot of a display's CoreGraphics identity and geometry.
/// Allows display selection, Dock-aware trigger clamping, and seam detection
/// to be unit-tested deterministically on single-display CI machines.
public struct DisplayDescriptor: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let isBuiltin: Bool

    public init(
        displayID: CGDirectDisplayID,
        frame: CGRect,
        visibleFrame: CGRect,
        isBuiltin: Bool
    ) {
        self.displayID = displayID
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isBuiltin = isBuiltin
    }
}

/// Pure display-selection engine backed by `CGDirectDisplayID` and `CGDisplayIsBuiltin`.
public enum DisplaySelector {
    /// Extracts the CoreGraphics `CGDirectDisplayID` for an `NSScreen`, or `0` if unavailable.
    @MainActor
    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return 0
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    /// Snapshots an `NSScreen` into a pure `DisplayDescriptor`, querying `CGDisplayIsBuiltin`.
    @MainActor
    public static func descriptor(for screen: NSScreen) -> DisplayDescriptor {
        let id = displayID(for: screen)
        let isBuiltin = id != 0 ? (CGDisplayIsBuiltin(id) != 0) : false
        return DisplayDescriptor(
            displayID: id,
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            isBuiltin: isBuiltin
        )
    }

    @MainActor
    public static func descriptors(for screens: [NSScreen]) -> [DisplayDescriptor] {
        screens.map(descriptor(for:))
    }

    /// Selects the target display for `mode` without assuming external displays sit at `screens[1]`.
    public static func selectDisplay(
        from displays: [DisplayDescriptor],
        mode: DisplayTargetMode,
        cursorPoint: CGPoint? = nil,
        activeDisplayID: CGDirectDisplayID? = nil,
        mainDisplayID: CGDirectDisplayID? = nil
    ) -> DisplayDescriptor? {
        guard !displays.isEmpty else { return nil }

        switch mode {
        case .primaryOnly:
            return displays.first
        case .externalOnly:
            return displays.first(where: { !$0.isBuiltin }) ?? displays.first
        case .followCursor:
            if let point = cursorPoint {
                if let exact = displays.first(where: { $0.frame.contains(point) }) {
                    return exact
                }
                if let inset = displays.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(point) }) {
                    return inset
                }
            }
            if let activeID = activeDisplayID,
               let active = displays.first(where: { $0.displayID == activeID }) {
                return active
            }
            if let mainID = mainDisplayID,
               let main = displays.first(where: { $0.displayID == mainID }) {
                return main
            }
            return displays.first
        }
    }

    /// Resolves the live `NSScreen` matching `mode`, tracking identity by `CGDirectDisplayID`.
    @MainActor
    public static func selectScreen(
        from screens: [NSScreen],
        mode: DisplayTargetMode,
        cursorPoint: NSPoint? = nil,
        activeDisplayID: CGDirectDisplayID? = nil,
        mainScreen: NSScreen? = NSScreen.main
    ) -> NSScreen? {
        guard !screens.isEmpty else { return nil }
        let descriptors = descriptors(for: screens)
        let mainID = mainScreen.map { displayID(for: $0) }
        guard let selected = selectDisplay(
            from: descriptors,
            mode: mode,
            cursorPoint: cursorPoint,
            activeDisplayID: activeDisplayID,
            mainDisplayID: mainID
        ) else {
            return nil
        }
        if selected.displayID != 0,
           let matched = screens.first(where: { displayID(for: $0) == selected.displayID }) {
            return matched
        }
        return screens.first(where: { $0.frame == selected.frame }) ?? screens.first
    }
}

public enum DisplayTargetMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case followCursor = "followCursor"
    case primaryOnly = "primaryOnly"
    case externalOnly = "externalOnly"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followCursor: "Follow Active Cursor Screen (Recommended)"
        case .primaryOnly: "Primary Display Only"
        case .externalOnly: "External Display Only"
        }
    }

    @MainActor
    public var localizedDisplayName: String {
        switch self {
        case .followCursor: return "display.target.followCursor".localized
        case .primaryOnly: return "display.target.primaryOnly".localized
        case .externalOnly: return "display.target.externalOnly".localized
        }
    }

    public var systemIcon: String {
        switch self {
        case .followCursor: "cursorarrow.and.square.on.square.dashed"
        case .primaryOnly: "laptopcomputer"
        case .externalOnly: "display.2"
        }
    }
}
