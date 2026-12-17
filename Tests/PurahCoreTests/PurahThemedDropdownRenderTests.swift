import AppKit
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Purah Themed Dropdown Rendering")
@MainActor
struct PurahThemedDropdownRenderTests {
    private static var shouldCapture: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["PURAH_CAPTURE_DROPDOWN"] == "1" || env["PURAH_CAPTURE_DROPDOWN_RENDERS"] == "1"
    }

    private func outputDirectory() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/dropdown-acceptance", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Global-to-window frame conversion handles flipped NSHostingView without double-flipping")
    func globalToWindowConversionMatchesFlippedAndUnflippedContentViews() {
        // NSHostingView is flipped (top-left origin), matching SwiftUI's .global space.
        let hosting = NSHostingView(rootView: Color.clear.frame(width: 400, height: 920))
        hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 920)
        #expect(hosting.isFlipped)

        // Music drawer sits near the bottom of the rail (top-left y=650..780).
        let triggerRect = CGRect(x: 340, y: 620, width: 24, height: 22)
        let panelRect = CGRect(x: 144, y: 644, width: 220, height: 136)

        let panelWindowRect = InDrawerDropdownFrameMath.windowRect(
            fromGlobalTopLeft: panelRect,
            in: hosting
        )
        // Bottom-left window y must be 920 - (644 + 136) = 140, NOT 644.
        #expect(panelWindowRect == CGRect(x: 144, y: 140, width: 220, height: 136))

        // Clicking "Switch Lyrics Version" near the top of the panel (y ≈ 260 in window coords)
        // must be recognized as inside the dropdown so mouseDown does not close it.
        #expect(InDrawerDropdownFrameMath.containsWindowPoint(
            NSPoint(x: 240, y: 260),
            triggerFrame: triggerRect,
            panelFrame: panelRect,
            in: hosting
        ))
        // A click near the mirrored top of the window (y ≈ 700) is outside.
        #expect(!InDrawerDropdownFrameMath.containsWindowPoint(
            NSPoint(x: 240, y: 700),
            triggerFrame: triggerRect,
            panelFrame: panelRect,
            in: hosting
        ))

        // Unflipped plain NSView must still map the same top-left rect to y=140.
        let plain = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 920))
        #expect(!plain.isFlipped)
        #expect(InDrawerDropdownFrameMath.windowRect(fromGlobalTopLeft: panelRect, in: plain) == panelWindowRect)
    }

    @Test("Context menu dismisses synchronously when its drawer collapses or switches")
    func contextMenuDismissesWithDrawer() async {
        let suiteName = TestDefaults.uniqueName("test_context_menu_drawer_dismiss")
        let defaults = TestDefaults.make(suiteName)
        defer {
            PurahContextMenuController.shared.dismiss()
            defaults.removePersistentDomain(forName: suiteName)
        }
        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.activeDrawerPodId = "music"

        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "pin", title: "Pin Drawer", showsCheckmark: false, action: {}))
        ]
        let owner = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))

        // 1. Dismissing the active drawer immediately hides the floating menu.
        PurahContextMenuController.shared.show(
            entries: entries,
            at: NSPoint(x: 200, y: 200),
            store: store,
            colorScheme: .dark,
            ownerView: owner
        )
        #expect(PurahContextMenuController.shared.isVisible)
        #expect(store.activeContextMenuScreenFrame != nil)

        store.dismissActiveDrawer()
        #expect(!PurahContextMenuController.shared.isVisible)
        #expect(store.activeContextMenuScreenFrame == nil)

        // 2. Switching to another drawer also dismisses the menu.
        store.activeDrawerPodId = "music"
        PurahContextMenuController.shared.show(
            entries: entries,
            at: NSPoint(x: 200, y: 200),
            store: store,
            colorScheme: .dark,
            ownerView: owner
        )
        #expect(PurahContextMenuController.shared.isVisible)

        store.activeDrawerPodId = "todo"
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!PurahContextMenuController.shared.isVisible)

        // 3. Unmounting the owning view dismisses the menu (e.g. unpinned drawer card).
        PurahContextMenuController.shared.show(
            entries: entries,
            at: NSPoint(x: 200, y: 200),
            store: store,
            colorScheme: .light,
            ownerView: owner
        )
        #expect(PurahContextMenuController.shared.isVisible)
        let expectedLightAppearance: NSAppearance.Name =
            PurahSurfaceTokens(colorScheme: .light).isDark ? .darkAqua : .aqua
        #expect(PurahContextMenuController.shared.currentPanelAppearanceName == expectedLightAppearance)
        PurahContextMenuController.shared.dismiss(ifOwnedBy: owner)
        #expect(!PurahContextMenuController.shared.isVisible)
    }

    @Test("Context menu panel sizes and renders submenu parents and checkmarked items")
    func contextMenuSubmenuAndCheckmarkLayout() {
        let tokens = PurahSurfaceTokens(themePack: BuiltInThemePacks.liquidNative, colorScheme: .dark)
        let children: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "none", title: "Never", isSelected: true, showsCheckmark: true, action: {})),
            .separator("freq"),
            .item(PurahDropdownItem(id: "daily", title: "Daily", showsCheckmark: true, action: {})),
            .item(PurahDropdownItem(id: "weekly", title: "Weekly", showsCheckmark: true, action: {}))
        ]
        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "repeat", title: "Repeat", systemImage: "repeat", children: children)),
            .separator("cfg"),
            .item(PurahDropdownItem(id: "configure", title: "Configure...", showsCheckmark: false, action: {}))
        ]
        let hosting = NSHostingView(
            rootView: PurahContextMenuPanelView(entries: entries, tokens: tokens, onSelect: { _ in })
                .environment(\.colorScheme, .dark)
        )
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.layoutSubtreeIfNeeded()
        // 2 rows (48) + 1 separator (7) + 8 vertical padding = 63pt
        #expect(hosting.fittingSize.width == 208)
        #expect(hosting.fittingSize.height == 63)
    }

    @Test("Menu keyboard navigator skips disabled rows, wraps, and enters/exits submenus")
    func menuKeyboardNavigatorTransitions() {
        let subChildren: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "sub-1", title: "Daily", action: {})),
            .item(PurahDropdownItem(id: "sub-2", title: "Weekly", action: {}))
        ]
        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "copy", title: "Copy", isDisabled: true, action: {})),
            .item(PurahDropdownItem(id: "paste", title: "Paste", action: {})),
            .separator("sep"),
            .item(PurahDropdownItem(id: "repeat", title: "Repeat", children: subChildren))
        ]

        // Down skips disabled "copy" and lands on "paste", then "repeat", then wraps.
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 125, entries: entries, highlightedID: nil, hasParentSubmenu: false) == .highlight("paste"))
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 125, entries: entries, highlightedID: "paste", hasParentSubmenu: false) == .highlight("repeat"))
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 125, entries: entries, highlightedID: "repeat", hasParentSubmenu: false) == .highlight("paste"))

        // Up from nil starts at last enabled item ("repeat").
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 126, entries: entries, highlightedID: nil, hasParentSubmenu: false) == .highlight("repeat"))

        // Enter / Right arrow on submenu item opens submenu; Enter on leaf activates it.
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 36, entries: entries, highlightedID: "repeat", hasParentSubmenu: false) == .openSubmenu("repeat"))
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 124, entries: entries, highlightedID: "repeat", hasParentSubmenu: false) == .openSubmenu("repeat"))
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 36, entries: entries, highlightedID: "paste", hasParentSubmenu: false) == .activate("paste"))

        // Left arrow / Backspace closes submenu only when inside one.
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 123, entries: entries, highlightedID: "paste", hasParentSubmenu: false) == .ignore)
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 123, entries: subChildren, highlightedID: "sub-1", hasParentSubmenu: true) == .closeSubmenu)
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 51, entries: subChildren, highlightedID: "sub-1", hasParentSubmenu: true) == .closeSubmenu)

        // Escape dismisses.
        #expect(PurahMenuKeyboardNavigator.handle(keyCode: 53, entries: entries, highlightedID: "paste", hasParentSubmenu: false) == .dismiss)
    }

    @Test("Context menu controller navigates submenu and activates leaf item via keyboard")
    func contextMenuKeyboardNavigationEndToEnd() {
        defer { PurahContextMenuController.shared.dismiss() }
        var selectedDaily = false
        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "repeat",
                title: "Repeat",
                children: [
                    .item(PurahDropdownItem(id: "daily", title: "Daily", action: { selectedDaily = true })),
                    .item(PurahDropdownItem(id: "weekly", title: "Weekly", action: {}))
                ]
            ))
        ]
        PurahContextMenuController.shared.show(
            entries: entries,
            at: NSPoint(x: 200, y: 200),
            store: nil,
            colorScheme: .dark
        )
        #expect(PurahContextMenuController.shared.isVisible)

        // Down highlights "repeat"; Return enters submenu and pre-highlights "daily".
        #expect(PurahContextMenuController.shared.handleKeyCode(125))
        #expect(PurahContextMenuController.shared.activeSession?.highlightedID == "repeat")
        #expect(PurahContextMenuController.shared.handleKeyCode(36))
        #expect(PurahContextMenuController.shared.activeSession?.submenuPath.map(\.id) == ["repeat"])
        #expect(PurahContextMenuController.shared.activeSession?.highlightedID == "daily")

        // Left exits back to root with "repeat" highlighted, Right re-enters, Return activates "daily" and closes.
        #expect(PurahContextMenuController.shared.handleKeyCode(123))
        #expect(PurahContextMenuController.shared.activeSession?.submenuPath.isEmpty == true)
        #expect(PurahContextMenuController.shared.activeSession?.highlightedID == "repeat")
        #expect(PurahContextMenuController.shared.handleKeyCode(124))
        #expect(PurahContextMenuController.shared.handleKeyCode(36))
        #expect(selectedDaily)
        #expect(!PurahContextMenuController.shared.isVisible)
    }

    @Test("Menu blur backdrop configures withinWindow vs behindWindow with menu material, active state, and click-through")
    func menuBlurBackdropInvariants() {
        for placement in [PurahMenuBackdropPlacement.withinWindow, .behindWindow] {
            let expectedBlending: NSVisualEffectView.BlendingMode =
                (placement == .behindWindow ? .behindWindow : .withinWindow)
            for scheme in [ColorScheme.dark, ColorScheme.light] {
                let view = PurahMenuBlurBackdropView.makeConfiguredView(
                    colorScheme: scheme,
                    placement: placement
                )
                #expect(view.blendingMode == expectedBlending)
                #expect(view.state == .active)
                #expect(view.material == .menu)
                #expect(!view.isEmphasized)
                #expect(view.alphaValue == 1.0)
                #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
                let expectedName: NSAppearance.Name = (scheme == .dark) ? .darkAqua : .aqua
                #expect(view.appearance?.name == expectedName)
            }
        }
    }

    @Test("Context menu and dropdown render cleanly across Liquid Glass and Daylight Paper in light and dark modes")
    func menuSurfacesRenderAcrossLiquidGlassAndDaylightPaper() throws {
        let cases: [(name: String, pack: PurahThemePack, scheme: ColorScheme)] = [
            ("liquid-dark", BuiltInThemePacks.liquidNative, .dark),
            ("liquid-light", BuiltInThemePacks.liquidNative, .light),
            ("daylight-light", BuiltInThemePacks.daylightPaper, .light),
            ("daylight-dark", BuiltInThemePacks.daylightPaper, .dark)
        ]

        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "openai", title: "OpenAI", systemImage: "network", isSelected: true)),
            .separator("providers"),
            .item(PurahDropdownItem(id: "anthropic", title: "Anthropic", systemImage: "sparkles")),
            .item(PurahDropdownItem(id: "local", title: "Local Model", systemImage: "desktopcomputer"))
        ]

        for item in cases {
            let tokens = PurahSurfaceTokens(themePack: item.pack, colorScheme: item.scheme)

            // 1. Context menu panel
            let contextHosting = NSHostingView(
                rootView: PurahContextMenuPanelView(entries: entries, tokens: tokens, onSelect: { _ in })
                    .environment(\.colorScheme, item.scheme)
            )
            contextHosting.sizingOptions = [.intrinsicContentSize]
            contextHosting.appearance = NSAppearance(named: item.scheme == .dark ? .darkAqua : .aqua)
            contextHosting.layoutSubtreeIfNeeded()
            // 3 rows (72) + 1 separator (7) + 8 vertical padding = 87pt
            #expect(contextHosting.fittingSize.width == 208, "\(item.name) context menu width mismatch")
            #expect(contextHosting.fittingSize.height == 87, "\(item.name) context menu height mismatch")

            contextHosting.frame = NSRect(origin: .zero, size: contextHosting.fittingSize)
            contextHosting.layoutSubtreeIfNeeded()
            contextHosting.displayIfNeeded()
            let contextBitmap = try #require(contextHosting.bitmapImageRepForCachingDisplay(in: contextHosting.bounds))
            contextHosting.cacheDisplay(in: contextHosting.bounds, to: contextBitmap)
            #expect(contextBitmap.pixelsWide > 0 && contextBitmap.pixelsHigh > 0)

            // 2. Inline expanded dropdown panel
            let size = CGSize(width: 280, height: 180)
            let dropdownView = ZStack(alignment: .topLeading) {
                Color(red: 0.86, green: 0.12, blue: 0.58)
                PurahDropdown(
                    entries: entries,
                    presentation: .inline(),
                    panelWidth: 208,
                    panelMaxHeight: 240,
                    triggerHeight: 26,
                    startsExpanded: true,
                    tokensOverride: tokens
                ) {
                    Text("Provider")
                        .font(tokens.bodyFont(size: 10, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .padding(16)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, item.scheme)

            let dropdownHosting = NSHostingView(rootView: dropdownView)
            dropdownHosting.frame = NSRect(origin: .zero, size: size)
            dropdownHosting.appearance = NSAppearance(named: item.scheme == .dark ? .darkAqua : .aqua)
            dropdownHosting.layoutSubtreeIfNeeded()
            dropdownHosting.displayIfNeeded()

            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            bitmap.size = size
            dropdownHosting.cacheDisplay(in: dropdownHosting.bounds, to: bitmap)

            var panelPixels = 0
            var magentaPixels = 0
            for y in 50..<110 {
                for x in 20..<220 {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    panelPixels += 1
                    if color.redComponent > 0.7,
                       color.blueComponent > 0.4,
                       color.greenComponent < 0.35 {
                        magentaPixels += 1
                    }
                }
            }
            let magentaShare = Double(magentaPixels) / Double(max(panelPixels, 1))
            #expect(magentaShare < 0.05, "\(item.name) inline dropdown leaked backdrop: \(magentaShare)")
        }
    }

    @Test("Expanded panel renders rows over an opaque themed surface")
    func expandedPanelRendersRows() throws {
        guard Self.shouldCapture else { return }

        let dir = try outputDirectory()
        let cases: [(name: String, pack: PurahThemePack, scheme: ColorScheme)] = [
            ("liquid-dark", BuiltInThemePacks.liquidNative, .dark),
            ("liquid-light", BuiltInThemePacks.liquidNative, .light),
            ("daylight-light", BuiltInThemePacks.daylightPaper, .light),
            ("daylight-dark", BuiltInThemePacks.daylightPaper, .dark),
            ("tactile-dark", BuiltInThemePacks.tactileStudio, .dark),
            ("sheikah-dark", BuiltInThemePacks.sheikahSlate, .dark)
        ]

        for item in cases {
            let tokens = PurahSurfaceTokens(themePack: item.pack, colorScheme: item.scheme)
            let size = CGSize(width: 300, height: 220)
            let view = ZStack(alignment: .topLeading) {
                Color(red: 0.86, green: 0.12, blue: 0.58)
                PurahDropdown(
                    entries: [
                        .item(PurahDropdownItem(
                            id: "openai",
                            title: "OpenAI",
                            systemImage: "network",
                            isSelected: true
                        )),
                        .separator("providers"),
                        .item(PurahDropdownItem(
                            id: "anthropic",
                            title: "Anthropic",
                            systemImage: "sparkles"
                        )),
                        .item(PurahDropdownItem(
                            id: "local",
                            title: "Local Model",
                            systemImage: "desktopcomputer"
                        ))
                    ],
                    presentation: .inline(),
                    panelWidth: 220,
                    panelMaxHeight: 240,
                    triggerHeight: 28,
                    startsExpanded: true,
                    tokensOverride: tokens
                ) {
                    Text("Provider")
                        .font(tokens.bodyFont(size: 10, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(tokens.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .padding(20)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, item.scheme)

            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: item.scheme == .dark ? .darkAqua : .aqua)
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            hosting.layoutSubtreeIfNeeded()

            let scale: CGFloat = 2
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int((size.width * scale).rounded()),
                pixelsHigh: Int((size.height * scale).rounded()),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            bitmap.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

            // The panel starts 30pt below the top-leading trigger and is at
            // least four fixed rows tall. Every pixel in that band should be
            // panel, not the magenta backdrop behind it.
            var panelPixels = 0
            var magentaPixels = 0
            for y in Int(56 * scale)..<Int(116 * scale) {
                for x in Int(24 * scale)..<Int(236 * scale) {
                    guard let color = bitmap.colorAt(x: x, y: y)?
                        .usingColorSpace(.deviceRGB) else { continue }
                    panelPixels += 1
                    if color.redComponent > 0.7,
                       color.blueComponent > 0.4,
                       color.greenComponent < 0.35 {
                        magentaPixels += 1
                    }
                }
            }
            let magentaShare = Double(magentaPixels) / Double(max(panelPixels, 1))
            #expect(magentaShare < 0.05, "\(item.name) panel leaked the backdrop: \(magentaShare)")

            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("\(item.name).png"), options: .atomic)
        }
    }

    @Test("Follow-up slash menu elevates bottomRefineBar above topStatusBar and uses high-opacity withinWindow backing")
    func followUpSlashMenuZIndexAndOpaqueBacking() throws {
        // 1. Follow-up slash menu zIndex strictly exceeds topStatusBar (100) only when open on .followUp.
        #expect(
            AIAssistantRoleWorkbenchView.bottomRefineBarZIndex(
                isSlashMenuVisible: true,
                slashTarget: .followUp
            ) > 100
        )
        #expect(
            AIAssistantRoleWorkbenchView.bottomRefineBarZIndex(
                isSlashMenuVisible: false,
                slashTarget: .followUp
            ) < 100
        )
        #expect(
            AIAssistantRoleWorkbenchView.bottomRefineBarZIndex(
                isSlashMenuVisible: true,
                slashTarget: .composer
            ) < 100
        )

        // 2. Within-window menu surfaces across every backdrop mode stay high-opacity so drawer text never bleeds through.
        for mode in [PurahThemeBackdropMode.hudGlass, .frostedMaterial, .opaqueMatte] {
            for isDark in [true, false] {
                let veil = PurahMenuSurfaceBackground<RoundedRectangle>.backdropVeilOpacity(
                    backdropMode: mode,
                    placement: .withinWindow,
                    isDark: isDark,
                    cardFillOpacity: 0.76
                )
                #expect(veil >= 0.94, "withinWindow veil for \(mode) dark=\(isDark) too translucent: \(veil)")
            }
        }

        // 3. Render AISlashSuggestionsPopupView over vivid magenta across all 4 built-in themes and verify zero bleed-through.
        let suite = TestDefaults.uniqueName("test_slash_popup_opacity")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let aiState = AIAssistantPluginState(storage: ScopedPluginStorage(pluginId: "ai", defaults: defaults))
        aiState.checkSlashTrigger(in: "/", cursorLocation: 1, editing: .followUp)
        #expect(aiState.isSlashMenuVisible)
        #expect(!aiState.filteredSlashCommands.isEmpty)

        let packs: [(String, PurahThemePack)] = [
            ("liquidNative", BuiltInThemePacks.liquidNative),
            ("sheikahSlate", BuiltInThemePacks.sheikahSlate),
            ("daylightPaper", BuiltInThemePacks.daylightPaper),
            ("tactileStudio", BuiltInThemePacks.tactileStudio)
        ]

        let savedThemeId = ThemePackStore.shared.activeThemePackId
        defer { ThemePackStore.shared.setActiveThemePack(id: savedThemeId) }

        let size = CGSize(width: 280, height: 180)
        for (name, pack) in packs {
            ThemePackStore.shared.setActiveThemePack(id: pack.id)
            for scheme in [ColorScheme.dark, .light] {
                let popupView = ZStack {
                    Color(red: 0.86, green: 0.12, blue: 0.58)
                    AISlashSuggestionsPopupView(
                        state: aiState,
                        palette: ThemeManager.shared.palette,
                        onSelect: { _ in }
                    )
                    .padding(12)
                }
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, scheme)

                let hosting = NSHostingView(rootView: popupView)
                hosting.frame = NSRect(origin: .zero, size: size)
                hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                hosting.layoutSubtreeIfNeeded()
                hosting.displayIfNeeded()

                let bitmap = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(size.width),
                    pixelsHigh: Int(size.height),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
                bitmap.size = size
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

                var interiorPixels = 0
                var magentaPixels = 0
                for y in 40..<140 {
                    for x in 40..<240 {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                        interiorPixels += 1
                        if color.redComponent > 0.7,
                           color.blueComponent > 0.4,
                           color.greenComponent < 0.35 {
                            magentaPixels += 1
                        }
                    }
                }
                let share = Double(magentaPixels) / Double(max(interiorPixels, 1))
                #expect(share < 0.05, "\(name) (\(scheme)) slash popup leaked magenta backdrop: \(share)")
            }
        }
    }

    @Test("Inline PurahDropdown inside purahRecessedWell and liquidCardBackground renders unclipped below container")
    func inlineDropdownInsideRecessedWellAndCardIsUnclipped() throws {
        let tokens = PurahSurfaceTokens(themePack: BuiltInThemePacks.liquidNative, colorScheme: .dark)
        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "reminders", title: "Reminders", isSelected: true)),
            .item(PurahDropdownItem(id: "work", title: "Work")),
            .item(PurahDropdownItem(id: "personal", title: "Personal"))
        ]
        let size = CGSize(width: 260, height: 160)

        for containerName in ["recessedWell", "liquidCard"] {
            let triggerRow = HStack(spacing: 6) {
                Text("Add a task...")
                    .font(tokens.bodyFont(size: 10.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                Spacer()
                PurahDropdown(
                    entries: entries,
                    presentation: .inline(expandsUpward: false, alignTrailing: true),
                    panelWidth: 164,
                    panelMaxHeight: 160,
                    triggerHeight: 20,
                    startsExpanded: true,
                    tokensOverride: tokens
                ) {
                    Text("Reminders")
                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)

            let scene = ZStack(alignment: .top) {
                Color(red: 0.86, green: 0.12, blue: 0.58)
                Group {
                    if containerName == "recessedWell" {
                        triggerRow.purahRecessedWell(cornerRadius: 6, isFocused: true)
                    } else {
                        triggerRow.liquidCardBackground(cornerRadius: 8)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)

            let hosting = NSHostingView(rootView: scene)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()

            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            bitmap.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

            // Container occupies y ≈ 10..40; expanded panel occupies y ≈ 42..120, x ≈ 78..241.
            // If `.clipShape` clips foreground content, this band would be 100% magenta.
            var panelPixels = 0
            var magentaPixels = 0
            for y in 52..<108 {
                for x in 90..<230 {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    panelPixels += 1
                    if color.redComponent > 0.7,
                       color.blueComponent > 0.4,
                       color.greenComponent < 0.35 {
                        magentaPixels += 1
                    }
                }
            }
            let magentaShare = Double(magentaPixels) / Double(max(panelPixels, 1))
            #expect(
                magentaShare < 0.05,
                "\(containerName) clipped inline dropdown panel below its bounds (magentaShare=\(magentaShare))"
            )
        }
    }
}
