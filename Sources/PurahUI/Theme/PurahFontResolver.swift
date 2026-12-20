import SwiftUI
import AppKit
import CoreText
import PurahCore

public final class PurahFontResolver: @unchecked Sendable {
    public static let shared = PurahFontResolver()

    private static let supportedFontExtensions: Set<String> = ["ttf", "otf", "ttc", "otc"]

    private var cache: [String: Bool] = [:]
    private var registeredFontURLs: Set<URL> = []
    private let lock = NSLock()

    private init() {}

    /// Idempotently registers any bundled `.ttf` / `.otf` fonts declared in
    /// `pack.bundledFonts` for process-wide use via CoreText. Repeated calls for the
    /// same canonical file URL are $O(1)$ no-ops.
    @MainActor
    public static func registerBundledFontsIfNeeded(
        for pack: PurahThemePack,
        store: ThemePackStore
    ) {
        guard let fontPaths = pack.bundledFonts, !fontPaths.isEmpty else { return }
        for relativePath in fontPaths {
            guard let fontURL = store.resolveBundleAssetURL(themeId: pack.id, relativePath: relativePath) else {
                continue
            }
            let ext = fontURL.pathExtension.lowercased()
            guard supportedFontExtensions.contains(ext) else { continue }
            shared.registerFontIfNeeded(at: fontURL)
        }
    }

    public func registerFontIfNeeded(at url: URL) {
        let canonical = url.standardizedFileURL
        lock.lock()
        if registeredFontURLs.contains(canonical) {
            lock.unlock()
            return
        }
        registeredFontURLs.insert(canonical)
        lock.unlock()

        CTFontManagerRegisterFontsForURL(canonical as CFURL, .process, nil)

        // Invalidate availability cache so newly registered families resolve immediately.
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }

    public static func systemDesignAlias(for name: String) -> Font.Design? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "new york", "ui-serif":
            return .serif
        case "sf mono", "ui-monospace":
            return .monospaced
        case "sf pro", "sf pro text", "sf pro display", "system", "system-ui", "-apple-system", "ui-sans-serif":
            return .default
        case "sf pro rounded", "sf rounded", "ui-rounded":
            return .rounded
        default:
            return nil
        }
    }

    public static func systemNSFontDesignAlias(for name: String) -> NSFontDescriptor.SystemDesign? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "new york", "ui-serif":
            return .serif
        case "sf mono", "ui-monospace":
            return .monospaced
        case "sf pro", "sf pro text", "sf pro display", "system", "system-ui", "-apple-system", "ui-sans-serif":
            return .default
        case "sf pro rounded", "sf rounded", "ui-rounded":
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

    public static func resolvedNSFont(
        preferredFamily: String?,
        cjkFamily: String?,
        fallbackDesign: NSFontDescriptor.SystemDesign,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        italic: Bool = false,
        isCJKLocale: Bool = false
    ) -> NSFont {
        let family = resolvedFontFamilyName(
            preferredFamily: preferredFamily,
            cjkFamily: cjkFamily,
            isCJKLocale: isCJKLocale
        )

        var font: NSFont?
        if let alias = family.flatMap({ systemNSFontDesignAlias(for: $0) }) {
            font = NSFont.systemFont(ofSize: size, weight: weight)
                .fontDescriptor
                .withDesign(alias)
                .map { NSFont(descriptor: $0, size: size) }
                ?? font
        } else if let family {
            let weightedDescriptor = NSFontDescriptor(fontAttributes: [
                .family: family,
                .traits: [NSFontDescriptor.TraitKey.weight: weight]
            ])
            let weightedCandidate = NSFont(descriptor: weightedDescriptor, size: size)
            if let weightedCandidate,
               weightedCandidate.familyName?.caseInsensitiveCompare(family) == .orderedSame {
                font = weightedCandidate
            } else {
                font = NSFont(name: family, size: size)
                    ?? NSFont(
                        descriptor: NSFontDescriptor(fontAttributes: [.family: family]),
                        size: size
                    )
                if let installedFont = font, weight.rawValue >= NSFont.Weight.semibold.rawValue {
                    font = NSFontManager.shared.convert(installedFont, toHaveTrait: .boldFontMask)
                }
            }
        }

        if font == nil {
            let systemFont = NSFont.systemFont(ofSize: size, weight: weight)
            font = systemFont.fontDescriptor.withDesign(fallbackDesign)
                .flatMap { NSFont(descriptor: $0, size: size) } ?? systemFont
        }

        guard let resolvedFont = font else { return NSFont.systemFont(ofSize: size, weight: weight) }
        guard italic else { return resolvedFont }
        let italicFont = NSFontManager.shared.convert(resolvedFont, toHaveTrait: .italicFontMask)
        return italicFont.pointSize > 0 ? italicFont : resolvedFont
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
        let installed = Self.matchesFontDescriptor(kCTFontNameAttribute, value: trimmed)
            || Self.matchesFontDescriptor(kCTFontFamilyNameAttribute, value: trimmed)
        cache[trimmed] = installed
        return installed
    }

    private static func matchesFontDescriptor(_ key: CFString, value: String) -> Bool {
        let attributes = [key: value] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes)
        let matches = CTFontDescriptorCreateMatchingFontDescriptors(descriptor, nil) as? [CTFontDescriptor]
        return !(matches ?? []).isEmpty
    }
}
