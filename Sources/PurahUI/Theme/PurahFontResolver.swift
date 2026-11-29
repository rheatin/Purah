import SwiftUI
import AppKit

public final class PurahFontResolver: @unchecked Sendable {
    public static let shared = PurahFontResolver()

    private var cache: [String: Bool] = [:]
    private let lock = NSLock()

    private init() {}

    public static func systemDesignAlias(for name: String) -> Font.Design? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "new york":
            return .serif
        case "sf mono":
            return .monospaced
        case "sf pro", "sf pro text", "sf pro display":
            return .default
        case "sf pro rounded", "sf rounded":
            return .rounded
        default:
            return nil
        }
    }

    public static func isFontInstalled(_ name: String) -> Bool {
        shared.isInstalled(name)
    }

    public static func resolvedFontFamilyName(
        preferredFamily: String?,
        cjkFamily: String?,
        isCJKLocale: Bool
    ) -> String? {
        if isCJKLocale,
           let cjkFamily, !cjkFamily.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isFontInstalled(cjkFamily) {
            return cjkFamily
        }
        if let preferredFamily,
           !preferredFamily.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isFontInstalled(preferredFamily) {
            return preferredFamily
        }
        return nil
    }

    public static func resolvedFont(
        preferredFamily: String?,
        cjkFamily: String?,
        fallbackDesign: Font.Design,
        size: CGFloat,
        weight: Font.Weight,
        isCJKLocale: Bool
    ) -> Font {
        guard let family = resolvedFontFamilyName(
            preferredFamily: preferredFamily,
            cjkFamily: cjkFamily,
            isCJKLocale: isCJKLocale
        ) else {
            return .system(size: size, weight: weight, design: fallbackDesign)
        }
        if let aliasDesign = systemDesignAlias(for: family) {
            return .system(size: size, weight: weight, design: aliasDesign)
        }
        return .custom(family, size: size).weight(weight)
    }

    private func isInstalled(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if Self.systemDesignAlias(for: trimmed) != nil {
            return true
        }
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[trimmed] {
            return cached
        }
        let installed = NSFont(name: trimmed, size: 12) != nil
            || (NSFontManager.shared.availableMembers(ofFontFamily: trimmed)?.isEmpty == false)
        cache[trimmed] = installed
        return installed
    }
}
