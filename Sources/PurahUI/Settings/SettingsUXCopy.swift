// Sources/PurahUI/Settings/SettingsUXCopy.swift
import Foundation
import PurahCore

/// Copy for settings, onboarding, permissions and marketplace strings whose
/// keys are new in this change.
///
/// Each call names the table key *and* its English text. Until the key lands in
/// the localization tables the English text is shown instead of the raw key, so
/// a page never reads `permissions.summary.progress` to a person; once the key
/// is registered, every language resolves through `LocalizationManager` as
/// usual.
@MainActor
enum SettingsUXCopy {
    static func text(_ key: String, _ english: String) -> String {
        let value = LocalizationManager.shared.localized(key)
        return value == key ? english : value
    }

    /// `String(format:)` over `text(_:_:)`. The English fallback must use the
    /// same specifiers, in the same order, as the table entry.
    static func format(_ key: String, _ english: String, _ arguments: CVarArg...) -> String {
        String(format: text(key, english), arguments: arguments)
    }
}
