// Sources/PurahCore/Services/PurahURLCommand.swift
import Foundation

/// Typed commands accepted through the `purah://` URL scheme.
///
/// External launchers (Shortcuts, Raycast, shell scripts) send strings over a
/// process boundary. Parsing them into a closed enum at the boundary keeps
/// routing logic pure, testable, and safe against malformed inputs.
public enum PurahURLCommand: Equatable, Sendable {
    case openDrawer(podId: String)
    case closeDrawer
    case toggleFreeze
    case openSettings(tab: String?, pluginId: String?)
    case createNote(title: String?, content: String, tag: String)
    case askAI(prompt: String, autoSend: Bool)
    case switchProfile(nameOrId: String)
    case switchTheme(themeId: String)

    public static let scheme = "purah"

    public static func parse(_ url: URL) -> PurahURLCommand? {
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let host = (components.host ?? "").lowercased()
        let pathSegments = components.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }

        func queryValue(_ names: String...) -> String? {
            guard let items = components.queryItems else { return nil }
            for name in names {
                if let value = items.first(where: { $0.name.lowercased() == name })?.value {
                    return value
                }
            }
            return nil
        }

        func queryBool(_ names: String...) -> Bool {
            for name in names {
                guard let raw = queryValue(name)?.lowercased() else { continue }
                if raw == "1" || raw == "true" || raw == "yes" {
                    return true
                }
            }
            return false
        }

        switch host {
        case "open":
            let rawPod = pathSegments.first ?? queryValue("pod", "id") ?? ""
            guard let podId = sanitizedIdentifier(rawPod) else { return nil }
            return .openDrawer(podId: podId)

        case "close", "dismiss":
            return .closeDrawer

        case "freeze", "toggle-freeze":
            return .toggleFreeze

        case "settings", "preferences":
            let rawTab = pathSegments.first ?? queryValue("tab")
            let tab = rawTab.flatMap(sanitizedIdentifier)
            let pluginId = queryValue("plugin", "pod").flatMap(sanitizedIdentifier)
            return .openSettings(tab: tab, pluginId: pluginId)

        case "note", "notes":
            let action = pathSegments.first?.lowercased()
            if let action, action != "new" && action != "create" {
                return nil
            }
            let title = queryValue("title")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedTitle = (title?.isEmpty == true) ? nil : title
            let content = queryValue("content", "body", "text") ?? ""
            let tag = queryValue("tag")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .createNote(title: normalizedTitle, content: content, tag: tag)

        case "ai":
            let action = pathSegments.first?.lowercased()
            if let action, action != "ask" && action != "prompt" {
                return nil
            }
            let prompt = (queryValue("prompt", "q", "text") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else { return nil }
            let autoSend = queryBool("send", "run", "submit")
            return .askAI(prompt: prompt, autoSend: autoSend)

        case "profile", "profiles":
            let raw = (pathSegments.first ?? queryValue("name", "id") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, raw.count <= 128 else { return nil }
            return .switchProfile(nameOrId: raw)

        case "theme", "themes":
            let raw = (pathSegments.first ?? queryValue("id", "name") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let themeId = sanitizedIdentifier(raw) else { return nil }
            return .switchTheme(themeId: themeId)

        default:
            return nil
        }
    }

    private static func sanitizedIdentifier(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !trimmed.contains("..") else {
            return nil
        }
        return trimmed
    }
}
