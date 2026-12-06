// Sources/PurahApp/Intents/PurahAppIntents.swift
import AppIntents
import Foundation
import PurahCore

/// Main-actor command dispatch bridge for macOS Shortcuts and Spotlight `AppIntents`.
///
/// Production routes into `AppDelegate.active?.handleURLCommand(_:)`. Tests can
/// override `commandHandler` to assert intent execution without launching AppKit.
@MainActor
public enum PurahAppIntentsDispatcher {
    #if DEBUG
    public static var commandHandler: ((PurahURLCommand) -> Bool)?
    #endif

    @discardableResult
    public static func dispatch(_ command: PurahURLCommand) -> Bool {
        #if DEBUG
        if let commandHandler {
            return commandHandler(command)
        }
        #endif
        guard let appDelegate = AppDelegate.active else {
            return false
        }
        appDelegate.handleURLCommand(command)
        return true
    }
}

public struct OpenPurahDrawerIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open Purah Drawer"
    public static let description = IntentDescription("Expands a mounted Purah edge drawer by pod ID.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Pod ID", default: "ai")
    public var podId: String

    public init() {}

    public init(podId: String) {
        self.podId = podId
    }

    public func perform() async throws -> some IntentResult {
        let trimmed = podId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        await MainActor.run {
            _ = PurahAppIntentsDispatcher.dispatch(.openDrawer(podId: trimmed))
        }
        return .result()
    }
}

public struct ClosePurahDrawerIntent: AppIntent {
    public static let title: LocalizedStringResource = "Close Purah Drawer"
    public static let description = IntentDescription("Dismisses the currently open unpinned Purah drawer.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MainActor.run {
            _ = PurahAppIntentsDispatcher.dispatch(.closeDrawer)
        }
        return .result()
    }
}

public struct CreatePurahNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Create Purah Note"
    public static let description = IntentDescription("Creates a new note in Purah Quick Notes and opens the Notes drawer.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Title")
    public var noteTitle: String?

    @Parameter(title: "Content")
    public var content: String

    @Parameter(title: "Tag")
    public var tag: String?

    public init() {}

    public init(noteTitle: String? = nil, content: String, tag: String? = nil) {
        self.noteTitle = noteTitle
        self.content = content
        self.tag = tag
    }

    public func perform() async throws -> some IntentResult {
        let cleanTitle = noteTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (cleanTitle?.isEmpty == true) ? nil : cleanTitle
        let resolvedTag = tag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        await MainActor.run {
            _ = PurahAppIntentsDispatcher.dispatch(
                .createNote(title: resolvedTitle, content: content, tag: resolvedTag)
            )
        }
        return .result()
    }
}

public struct AskPurahAIIntent: AppIntent {
    public static let title: LocalizedStringResource = "Ask Purah AI"
    public static let description = IntentDescription("Opens Purah AI and prefills a prompt (optional auto-send).")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Prompt")
    public var prompt: String

    @Parameter(title: "Auto-Send", default: false)
    public var autoSend: Bool

    public init() {}

    public init(prompt: String, autoSend: Bool = false) {
        self.prompt = prompt
        self.autoSend = autoSend
    }

    public func perform() async throws -> some IntentResult {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        await MainActor.run {
            _ = PurahAppIntentsDispatcher.dispatch(.askAI(prompt: trimmed, autoSend: autoSend))
        }
        return .result()
    }
}

public struct TogglePurahFreezeIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Freeze Purah Rails"
    public static let description = IntentDescription("Freezes or unfreezes Purah's ambient edge rails.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MainActor.run {
            _ = PurahAppIntentsDispatcher.dispatch(.toggleFreeze)
        }
        return .result()
    }
}

public struct SwitchPurahProfileIntent: AppIntent {
    public static let title: LocalizedStringResource = "Switch Purah Profile"
    public static let description = IntentDescription("Applies a saved Purah Context Profile by name or ID.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Profile Name")
    public var profileName: String

    public init() {}

    public init(profileName: String) {
        self.profileName = profileName
    }

    public func perform() async throws -> some IntentResult {
        let trimmed = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        await MainActor.run {
            _ = PurahAppIntentsDispatcher.dispatch(.switchProfile(nameOrId: trimmed))
        }
        return .result()
    }
}

public struct PurahAppShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenPurahDrawerIntent(),
            phrases: [
                "Open drawer in \(.applicationName)",
                "Show \(.applicationName) drawer"
            ],
            shortTitle: "Open Purah Drawer",
            systemImageName: "sidebar.right"
        )
        AppShortcut(
            intent: CreatePurahNoteIntent(),
            phrases: [
                "Create a note in \(.applicationName)",
                "New \(.applicationName) note"
            ],
            shortTitle: "Create Purah Note",
            systemImageName: "note.text"
        )
        AppShortcut(
            intent: AskPurahAIIntent(),
            phrases: [
                "Ask \(.applicationName) AI"
            ],
            shortTitle: "Ask Purah AI",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: TogglePurahFreezeIntent(),
            phrases: [
                "Toggle freeze in \(.applicationName)",
                "Freeze \(.applicationName) rails"
            ],
            shortTitle: "Toggle Freeze Rails",
            systemImageName: "eye.slash"
        )
    }
}
