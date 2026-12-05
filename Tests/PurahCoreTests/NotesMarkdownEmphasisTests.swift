import Testing
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Notes Markdown Emphasis")
@MainActor
struct NotesMarkdownEmphasisTests {
    private let sample = "Normal **bold** and *italic* text.\n\n> quoted\n\n```\n# comment\necho hi\n```\n"

    private func styledStorage(for pack: PurahThemePack) -> NSTextStorage {
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: .dark)
        let typography = NotesEditorTypography.resolve(
            tokens: tokens,
            overrideFontFamily: nil,
            bodySize: 11.5
        )
        let storage = NSTextStorage(string: sample)
        QuickNotesMarkdownHelper.styleAttributedString(
            storage,
            accentColor: NSColor(tokens.primaryAccent),
            typography: typography,
            ink: NotesEditorInk(
                primary: NSColor(tokens.hudPrimaryInk),
                secondary: NSColor(tokens.hudSecondaryInk)
            )
        )
        return storage
    }

    @Test("Bold text resolves to a visibly heavier face in every built-in theme")
    func boldIsVisible() {
        for pack in BuiltInThemePacks.all {
            let storage = styledStorage(for: pack)
            let location = (sample as NSString).range(of: "bold").location
            let font = storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont
            #expect(font?.fontDescriptor.symbolicTraits.contains(.bold) == true, "\(pack.id) bold")
        }
    }

    @Test("Italic text resolves to an italic face or a synthesized slant in every built-in theme")
    func italicIsVisible() {
        for pack in BuiltInThemePacks.all {
            let storage = styledStorage(for: pack)
            let location = (sample as NSString).range(of: "italic").location
            let font = storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont
            let obliqueness = storage.attribute(.obliqueness, at: location, effectiveRange: nil) as? CGFloat
            #expect(
                font?.fontDescriptor.symbolicTraits.contains(.italic) == true || (obliqueness ?? 0) > 0,
                "\(pack.id) italic font=\(font?.fontName ?? "nil")"
            )
        }
    }
}
