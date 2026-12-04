// Sources/PurahCore/Localization/LocalizationManager.swift
import Foundation
import Observation

public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case english = "en"
    case chinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System Default"
        case .english: return "English"
        case .chinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        }
    }
}

/// Namespace populated by per-locale table files (`LocalizationTable+*.swift`)
/// so translation edits stay scoped to one locale file instead of colliding
/// inside a single 3,400-line monolith.
enum LocalizationTables {
    static let all: [AppLanguage: [String: String]] = [
        .english: english,
        .chinese: chinese,
        .traditionalChinese: traditionalChinese,
    ]
}

@Observable
@MainActor
public final class LocalizationManager {
    public static let shared = LocalizationManager()

    private static let languageDefaultsKey = "purah.appLanguage"
    private let userDefaults: UserDefaults
    @ObservationIgnored private let tables: [AppLanguage: [String: String]] = LocalizationTables.all
    @ObservationIgnored private let englishTable: [String: String] = LocalizationTables.english
    @ObservationIgnored private var cachedSystemLanguage: AppLanguage
    @ObservationIgnored private var activeTable: [String: String]
    @ObservationIgnored nonisolated(unsafe) private var localeObserver: (any NSObjectProtocol)?

    public var currentLanguage: AppLanguage = .system {
        didSet {
            userDefaults.set(currentLanguage.rawValue, forKey: Self.languageDefaultsKey)
            refreshActiveTable()
        }
    }

    /// Observable counter bumped on `NSLocale.currentLocaleDidChangeNotification`
    /// so SwiftUI views observing `.system` language re-evaluate immediately.
    public private(set) var localeRevision: UInt64 = 0

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let resolvedSystem = Self.detectSystemLanguage()
        self.cachedSystemLanguage = resolvedSystem
        let initialLanguage: AppLanguage
        if let saved = userDefaults.string(forKey: Self.languageDefaultsKey),
           let lang = AppLanguage(rawValue: saved) {
            initialLanguage = lang
        } else {
            initialLanguage = .system
            userDefaults.set(AppLanguage.system.rawValue, forKey: Self.languageDefaultsKey)
        }
        self.currentLanguage = initialLanguage
        let effective = (initialLanguage == .system) ? resolvedSystem : initialLanguage
        self.activeTable = LocalizationTables.all[effective] ?? LocalizationTables.english

        self.localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cachedSystemLanguage = Self.detectSystemLanguage()
                self.refreshActiveTable()
                self.localeRevision &+= 1
            }
        }
    }

    deinit {
        if let observer = localeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private static func detectSystemLanguage() -> AppLanguage {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
        if preferred.hasPrefix("zh-hant") || preferred.hasPrefix("zh-tw") || preferred.hasPrefix("zh-hk") {
            return .traditionalChinese
        }
        if preferred.hasPrefix("zh") {
            return .chinese
        }
        return .english
    }

    private func refreshActiveTable() {
        let effective = (currentLanguage == .system) ? cachedSystemLanguage : currentLanguage
        activeTable = tables[effective] ?? englishTable
    }

    public var resolvedLanguage: AppLanguage {
        _ = localeRevision
        let selected = currentLanguage
        return selected == .system ? cachedSystemLanguage : selected
    }

    public func localized(_ key: String) -> String {
        _ = currentLanguage
        _ = localeRevision
        if let val = activeTable[key] {
            return val
        }
        if let val = englishTable[key] {
            return val
        }
        return key
    }

    /// Type-safe format helper for single-integer templates (`%d` / `%lld`),
    /// preventing `%@` vs integer format-specifier mismatches at call sites.
    public func formatted(_ key: String, int value: Int) -> String {
        String(format: localized(key), value)
    }

    /// Type-safe format helper for single-string templates (`%@`).
    public func formatted(_ key: String, string value: String) -> String {
        String(format: localized(key), value)
    }

    /// The keys defined in one table.
    @MainActor
    public static func keys(for language: AppLanguage) -> [String] {
        Array((shared.tables[language] ?? [:]).keys)
    }
}

public extension String {
    @MainActor
    var localized: String {
        LocalizationManager.shared.localized(self)
    }
}
