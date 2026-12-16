# Local patches to the vendored SwiftTerm

- **Upstream origin**: [`migueldeicaza/SwiftTerm`](https://github.com/migueldeicaza/SwiftTerm) (MIT License)
- **Vendored snapshot**: Imported at Purah commit `f7a21fd` (2026-10-08; post-Metal-renderer & Kitty-graphics upstream snapshot)

This is a checked-in copy, not a remote dependency: `Package.swift` points at
`.package(path: "Packages/SwiftTerm")`, so upstream never arrives on its own.
The only way a change lands here is a person copying a newer release in, and
that copy drops everything below unless it is re-applied by hand.

Check this list after any re-vendor, then run `swift build --disable-sandbox`
and open the Terminal drawer.

1. **`Package.swift`** — tools version bumped to 6.0, macOS deployment raised to
   `.macOS(.v14)`, per-target `.swiftLanguageMode(.v5)` declared, and
   `Apple/Metal/Shaders.metal`, `Mac/README.md`, and the unused macOS-excluded
   `iOS/` UIKit directory excluded from the target.
2. **`Mac/MacTerminalView.swift` & `Apple/TerminalViewDelegate.swift`, Swift 6.2 `@MainActor` isolated conformances** —
   `TerminalView` (`Mac/MacTerminalView.swift`) is annotated `@MainActor` with
   Swift 6.2 isolated-conformance syntax (`@MainActor NSTextInputClient`,
   `@MainActor TerminalDelegate`), and `TerminalViewDelegate`
   (`Apple/TerminalViewDelegate.swift`) is declared `@MainActor public protocol`
   so AppKit delegate implementations stay main-actor isolated without
   requiring isolated-conformance annotations at every conforming call site.
   Note: `@MainActor Protocol` in an inheritance clause requires Swift 6.2+,
   which is why CI pins the newest Xcode on `macos-15`.
3. **`Apple/Metal/MetalTerminalRenderer.swift`** — shaders embedded as source
   strings; the external Metal toolchain cryptex is not available at build time.
4. **`Mac/MacTerminalView.swift`, `FontSet.italicized`** — SGR 3 slants a font
   family that ships no italic face (PT Mono, SF Mono). `NSFontManager` returns
   the upright font for those, so the terminal drew italics as plain text. The
   shear matrix has to go through `CTFontCreateWithFontDescriptorAndOptions`;
   the `.matrix` attribute on `NSFontDescriptor` renders stray dots.
5. **`Mac/MacTerminalView.swift`, scroller** — `scrollerStyle` is `.overlay`
   instead of `.legacy`. The legacy style draws a permanent track down the
   right edge, which read as a scrollbar bolted onto the drawer card. The knob
   starts at `alphaValue = 0`, fades in from `scrollWheel`, and fades out 0.9s
   after the hand stops; it stays hidden entirely while `canScroll` is false.
   The scroller is `PurahScroller`, which draws a 4pt bar and nothing else:
   overlay style still paints a translucent slot, and that slot is the frame
   people saw around the bar.
6. **`Apple/AppleTerminalView.swift` & `Mac/MacTerminalView.swift`, column parity** —
   `scrollerWidth` matches `PurahScroller.barSlotWidth` (9pt) and `setupOptions` /
   `resetFont` use `getEffectiveWidth(size:)` just like `processSizeChange`, so
   changing font or opening a tab never leaves the PTY `ws_col` wider than the
   rendered grid (which caused `curl -#` progress bars to wrap onto new lines).
7. **`Apple/AppleTerminalView.swift` & `Mac/MacExtensions.swift`, transparent reverse-video & dim** —
   When `nativeBackgroundColor` is `.clear` over a glass drawer, `.defaultInvertedColor`
   (SGR 7 standout, used by zsh bracketed paste and TUIs) now renders opaque
   `nativeForegroundColor` as the highlight background and its opaque inverse as
   foreground ink instead of black text on transparent alpha=0. `dimmedColor`
   dims by alpha when the background is transparent so faint text stays faint
   in Light mode too.

Nothing else in the tree is modified.
