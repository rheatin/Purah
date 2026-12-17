// Sources/PurahCore/Services/CLIHarnessSettings.swift
import Foundation

public typealias CLIHarness = CLIHarnessSettings

/// One CLI pill's harness: where its binary lives and how it is invoked.
///
/// The old single `customCLIPath`/`customCLIArguments` pair was shared by all
/// four pills, so pointing Custom at `agy` also ran Claude/Pi/Codex through
/// `agy`. A harness belongs to the CLI it was entered under.
public struct CLIHarnessSettings: Codable, Sendable, Equatable {
    public var path: String
    public var arguments: String
    public var argumentsAreInferred: Bool
    public var discoveredContract: CLIDiscoveredContract?

    public init(
        path: String = "",
        arguments: String = "",
        argumentsAreInferred: Bool = false,
        discoveredContract: CLIDiscoveredContract? = nil
    ) {
        self.path = path
        self.arguments = arguments
        self.argumentsAreInferred = argumentsAreInferred
        self.discoveredContract = discoveredContract
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case arguments
        case argumentsAreInferred
        case discoveredContract
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        self.arguments = try container.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        self.argumentsAreInferred = try container.decodeIfPresent(Bool.self, forKey: .argumentsAreInferred) ?? false
        self.discoveredContract = try container.decodeIfPresent(CLIDiscoveredContract.self, forKey: .discoveredContract)
    }

    public static let empty = CLIHarnessSettings()

    public var isEmpty: Bool {
        path.isEmpty && arguments.isEmpty && !argumentsAreInferred && discoveredContract == nil
    }
}

public enum CLIHarnessStore {
    public static let storageKey = "cliHarnesses"

    public static func loadAll(from storage: any PurahPluginStorage) -> [String: CLIHarnessSettings] {
        storage.codable(forKey: storageKey, as: [String: CLIHarnessSettings].self) ?? [:]
    }

    public static func save(_ harnesses: [String: CLIHarnessSettings], to storage: any PurahPluginStorage) {
        storage.setCodable(harnesses.isEmpty ? nil : harnesses, forKey: storageKey)
    }

    /// Where a pre-per-pill harness belongs.
    ///
    /// The old pair was one override shared by all four pills, so it cannot be
    /// split by inspection alone. A binary that is the selected pill's own is
    /// that pill's row; anything else (a fork, an agent with a different name)
    /// was typed under Custom and only ran elsewhere because the fields were
    /// shared.
    public static func legacyHome(
        forPath path: String,
        selectedCLI: AICLIExecutable
    ) -> AICLIExecutable {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return selectedCLI }
        if CLITemplateProbe.knownFamily(for: trimmed)?.executable == selectedCLI {
            return selectedCLI
        }
        return .custom
    }

    /// Reads the selected CLI's harness, falling back to the legacy single
    /// pair for configurations written before per-CLI storage. Once the JSON
    /// table exists it is authoritative: a missing row means "use the preset",
    /// not "borrow another CLI's row".
    public static func harness(for cli: AICLIExecutable, in storage: any PurahPluginStorage) -> CLIHarnessSettings {
        if let all = storage.codable(forKey: storageKey, as: [String: CLIHarnessSettings].self) {
            return all[cli.rawValue] ?? .empty
        }
        let legacyPath = storage.string(forKey: "customCLIPath") ?? ""
        let legacyArgs = storage.string(forKey: "customCLIArguments") ?? ""
        guard !legacyPath.isEmpty || !legacyArgs.isEmpty else { return .empty }
        guard legacyHome(forPath: legacyPath, selectedCLI: cli) == cli else { return .empty }
        let source = storage.string(forKey: "customCLIArgumentsSource")
        return CLIHarnessSettings(
            path: legacyPath,
            arguments: legacyArgs,
            argumentsAreInferred: source == "inferred"
        )
    }
}
