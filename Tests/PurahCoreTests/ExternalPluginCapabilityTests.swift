// Tests/PurahCoreTests/ExternalPluginCapabilityTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

/// Covers the capability surface external (C-ABI) plugins reach without their
/// own symbols: manifest-declared dimensions, host-owned decomposition state,
/// pinned-child detection from the chip cache, and hover-only alert acks.
@Suite("External Plugin Capabilities")
@MainActor
struct ExternalPluginCapabilityTests {

    private func isolatedStore() -> PurahWorkspaceStore {
        PurahWorkspaceStore(
            userDefaults: TestDefaults.make(TestDefaults.uniqueName("test_extcap"))
        )
    }

    private func manifest(
        id: String = "com.example.ext",
        minimumDrawerHeight: Double? = nil,
        preferredDrawerHeight: Double? = nil,
        defaultDecomposed: Bool? = nil,
        pollingInterval: Double? = nil
    ) -> PurahPluginManifest {
        PurahPluginManifest(
            id: id,
            displayName: "External",
            systemIcon: "square",
            description: "external",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#888888",
            minimumDrawerHeight: minimumDrawerHeight,
            preferredDrawerHeight: preferredDrawerHeight,
            defaultDecomposed: defaultDecomposed,
            pollingInterval: pollingInterval
        )
    }

    // MARK: - Manifest-declared dimensions

    @Test("Manifest height bounds reach the plugin, with the ergonomic floor enforced")
    func testManifestHeights() {
        let plugin = DynamicABIPodPlugin(manifest: manifest(
            minimumDrawerHeight: 150,
            preferredDrawerHeight: 320
        ))
        let store = isolatedStore()

        #expect(plugin.minimumDrawerHeight(store: store) == 150)
        #expect(plugin.preferredDrawerHeight(store: store) == 320)
    }

    /// A plugin cannot opt out of the >= 120pt rule by declaring less.
    @Test("A declared minimum below the ergonomic floor is clamped up")
    func testMinimumHeightFloor() {
        let plugin = DynamicABIPodPlugin(manifest: manifest(minimumDrawerHeight: 80))
        let store = isolatedStore()

        #expect(plugin.minimumDrawerHeight(store: store) == 120)
    }

    /// Adaptive Tier Principle: min == preferred removes the expansion range.
    @Test("A preferred height equal to the minimum keeps a real expansion range")
    func testPreferredHeightKeepsRange() {
        let plugin = DynamicABIPodPlugin(manifest: manifest(
            minimumDrawerHeight: 120,
            preferredDrawerHeight: 120
        ))
        let store = isolatedStore()

        let minH = plugin.minimumDrawerHeight(store: store)
        let prefH = plugin.preferredDrawerHeight(store: store)
        #expect(prefH > minH)
    }

    @Test("No declared heights falls back to the host defaults")
    func testUndeclaredHeights() {
        let plugin = DynamicABIPodPlugin(manifest: manifest())
        let store = isolatedStore()

        #expect(plugin.minimumDrawerHeight(store: store) == 120)
        #expect(plugin.preferredDrawerHeight(store: store) >= 144)
    }

    // MARK: - Decomposition state

    /// Capability is not intent: exporting stepped symbols says the mode
    /// exists, not that it is the starting state. Without `defaultDecomposed`
    /// the base falls back to composite, so a plugin never lands in a
    /// presentation it did not ask for.
    @Test("Stepped capability alone does not make the pod start decomposed")
    func testDecompositionFallsBackToComposite() {
        let composite = DynamicABIPodPlugin(manifest: manifest(id: "composite"))
        let stepped = DynamicABIPodPlugin(
            manifest: manifest(id: "stepped"),
            steppedItemsFn: { _ in nil }
        )
        let store = isolatedStore()

        #expect(composite.isDecomposed(store: store) == false)
        #expect(store.externalPodDecomposed("stepped") == nil)
        #expect(stepped.isDecomposed(store: store) == false)
    }

    @Test("A plugin can declare stepped as its starting state")
    func testDeclaredDecomposedDefault() {
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(id: "declared", defaultDecomposed: true),
            steppedItemsFn: { _ in nil }
        )
        let store = isolatedStore()

        #expect(plugin.isDecomposed(store: store) == true)
    }

    /// The declaration is a default, not a lock: the user's toggle wins.
    @Test("The user's choice overrides the declared default")
    func testUserChoiceOverridesDeclaredDefault() {
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(id: "overridden", defaultDecomposed: true),
            steppedItemsFn: { _ in nil }
        )
        let store = isolatedStore()

        plugin.setDecomposed(false, store: store)
        #expect(plugin.isDecomposed(store: store) == false)
    }

    /// A plugin without stepped symbols cannot be decomposed even if it asks.
    @Test("Declaring a decomposed default without stepped symbols is ignored")
    func testDeclaredDefaultRequiresSteppedSymbols() {
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(id: "no-symbols", defaultDecomposed: true)
        )
        let store = isolatedStore()

        #expect(plugin.isDecomposed(store: store) == false)
    }

    @Test("The user's bar ↔ chips choice persists and overrides the default")
    func testDecompositionPersists() {
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(id: "com.example.persist"),
            steppedItemsFn: { _ in nil }
        )
        let defaults = TestDefaults.make("test_extcap_persist")
        let store = PurahWorkspaceStore(userDefaults: defaults)

        plugin.setDecomposed(false, store: store)
        #expect(plugin.isDecomposed(store: store) == false)

        // A second store over the same defaults — i.e. the next launch.
        let relaunched = PurahWorkspaceStore(userDefaults: defaults)
        #expect(plugin.isDecomposed(store: relaunched) == false)

        plugin.setDecomposed(true, store: relaunched)
        #expect(plugin.isDecomposed(store: PurahWorkspaceStore(userDefaults: defaults)))
    }

    @Test("A stacked pod never decomposes")
    func testStackedPodStaysComposite() {
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(id: "com.example.stacked"),
            steppedItemsFn: { _ in nil }
        )
        let store = isolatedStore()
        store.pods.append(plugin.manifest.makeDefaultSlotPod())
        store.mergePodWithNext(id: plugin.manifest.id)

        #expect(plugin.isDecomposed(store: store) == false)
    }

    // MARK: - Pinned children

    /// Pinning a chip must keep the canvas wide enough to hold its drawer;
    /// `hasPinnedItem(on:)` drives the window width.
    @Test("Pinning a cached chip marks the pod as having a pinned child")
    func testPinnedChildFromCache() {
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(id: "com.example.pinned"),
            steppedItemsFn: { _ in nil }
        )
        let store = isolatedStore()
        let items = [
            PurahPluginSubItem(id: "com.example.pinned-a", title: "A", systemIcon: "circle"),
            PurahPluginSubItem(id: "com.example.pinned-b", title: "B", systemIcon: "circle")
        ]
        PluginDynamicLoader.shared.cacheSteppedItems(items, for: plugin.manifest.id)
        defer { PluginDynamicLoader.shared.cacheSteppedItems([], for: plugin.manifest.id) }

        #expect(plugin.hasPinnedChild(store: store) == false)
        #expect(plugin.ownsSubItemId("com.example.pinned-b", store: store))

        store.togglePinItem(id: "com.example.pinned-b")
        #expect(plugin.hasPinnedChild(store: store) == true)
    }

    // MARK: - Host-driven polling

    @Test("Polling is only offered when both the symbol and the manifest interval exist")
    func testPollingRequiresSymbolAndInterval() {
        let noSymbol = DynamicABIPodPlugin(manifest: manifest(pollingInterval: 5))
        let noInterval = DynamicABIPodPlugin(
            manifest: manifest(pollingInterval: nil),
            onPollingTickFn: { _ in }
        )
        let both = DynamicABIPodPlugin(
            manifest: manifest(pollingInterval: 5),
            onPollingTickFn: { _ in }
        )

        #expect(noSymbol.preferredPollingInterval == nil)
        #expect(noInterval.preferredPollingInterval == nil)
        #expect(both.preferredPollingInterval == 5)
    }

    @Test("A zero or negative interval never schedules a timer")
    func testNonPositivePollingInterval() {
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(pollingInterval: 0),
            onPollingTickFn: { _ in }
        )
        #expect(plugin.preferredPollingInterval == nil)
    }

    // MARK: - Context payload

    @Test("The context payload carries the fields a stepped plugin needs")
    func testPayloadCarriesVisibleSubItemsAndPalette() throws {
        let payload = PurahABIContextPayload(
            pluginId: "com.example.ext",
            edge: "right",
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#FF6B6B",
            storageDirectoryPath: "/tmp/ext",
            visibleSubItemIds: ["com.example.ext-a"],
            isDecomposed: true,
            paletteStyle: "sheikah",
            primaryAccentHex: "#00D1FF",
            borderColorHex: "#333333"
        )

        let data = try JSONEncoder().encode(payload)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["visibleSubItemIds"] as? [String] == ["com.example.ext-a"])
        #expect(object["isDecomposed"] as? Bool == true)
        #expect(object["paletteStyle"] as? String == "sheikah")
        #expect(object["primaryAccentHex"] as? String == "#00D1FF")
        #expect(object["borderColorHex"] as? String == "#333333")
    }

    @MainActor
    private enum HostedUpdateProbe {
        static var calls: [(pointer: UnsafeMutableRawPointer, json: String)] = []
    }

    @Test("HostedPluginNSView mounts once, deduplicates identical payloads, updates the live pointer, and clears on dismantle")
    @MainActor
    func testHostedPluginViewCreatesOnceAndUpdatePointer() throws {
        HostedUpdateProbe.calls.removeAll()
        defer { HostedUpdateProbe.calls.removeAll() }

        var createCount = 0
        let sentinel = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
        defer { sentinel.deallocate() }

        let initialPayload = PurahABIContextPayload(
            pluginId: "com.example.hosted",
            edge: "right",
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#FF6B6B",
            storageDirectoryPath: "/tmp/hosted",
            theme: PurahABIThemeTokens.resolve(pack: BuiltInThemePacks.liquidNative, isDark: true)
        )
        let updatedPayload = PurahABIContextPayload(
            pluginId: "com.example.hosted",
            edge: "right",
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#D6D8DB",
            storageDirectoryPath: "/tmp/hosted",
            theme: PurahABIThemeTokens.resolve(pack: BuiltInThemePacks.obsidianMono, isDark: true)
        )

        let updateCallback: @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void = { ptr, cStr in
            let json = String(cString: cStr)
            MainActor.assumeIsolated {
                HostedUpdateProbe.calls.append((pointer: ptr, json: json))
            }
        }

        func makeHosted(_ payload: PurahABIContextPayload) -> HostedPluginNSView {
            HostedPluginNSView(
                makeView: {
                    createCount += 1
                    return (NSView(), sentinel)
                },
                payload: payload,
                updateFn: updateCallback,
                isIntrinsicSized: true,
                isSettingsView: false
            )
        }

        let controller = NSHostingController(rootView: makeHosted(initialPayload))
        let rootView = controller.view
        rootView.layoutSubtreeIfNeeded()

        // Re-rendering with the exact same payload must not emit a duplicate C-ABI call.
        controller.rootView = makeHosted(initialPayload)
        rootView.layoutSubtreeIfNeeded()
        #expect(createCount == 1)
        #expect(HostedUpdateProbe.calls.isEmpty)

        // Switching theme pushes exactly one C-ABI update with the live mounted pointer.
        controller.rootView = makeHosted(updatedPayload)
        rootView.layoutSubtreeIfNeeded()
        #expect(createCount == 1)
        #expect(HostedUpdateProbe.calls.count == 1)
        #expect(HostedUpdateProbe.calls.first?.pointer == sentinel)
        #expect(HostedUpdateProbe.calls.first?.json.contains("\"obsidian-mono\"") == true)

        // A second render with the same updated payload is deduplicated.
        controller.rootView = makeHosted(updatedPayload)
        rootView.layoutSubtreeIfNeeded()
        #expect(HostedUpdateProbe.calls.count == 1)

        // Dismantle clears the mounted pointer and cached payload so nothing can dangle.
        let coordinator = HostedPluginNSView.Coordinator()
        coordinator.mountedPointer = sentinel
        coordinator.lastSentPayload = updatedPayload
        HostedPluginNSView.dismantleNSView(NSView(), coordinator: coordinator)
        #expect(coordinator.mountedPointer == nil)
        #expect(coordinator.lastSentPayload == nil)
    }

    @Test("HostedPluginNSView with isSettingsView hosting an NSHostingView lays out inside ScrollView without re-entrant AttributeGraph crash")
    @MainActor
    func testHostedSettingsViewWithNestedNSHostingViewDoesNotCrash() {
        let payload = PurahABIContextPayload(
            pluginId: "com.example.hydration",
            edge: "right",
            railWidth: 8,
            slotHeight: 140,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#38BDF8",
            storageDirectoryPath: "/tmp/hydration",
            theme: PurahABIThemeTokens.resolve(pack: BuiltInThemePacks.liquidNative, isDark: true)
        )

        var capturedInnerView: NSView?
        let pluginSettings = HostedPluginNSView(
            makeView: {
                let inner = NSHostingView(
                    rootView: VStack(alignment: .leading, spacing: 8) {
                        Text("Hydration Settings")
                        Text("A longer description line that wraps cleanly across several lines at the settings column width without crashing SwiftUI AttributeGraph when opened from Purah Market.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                )
                capturedInnerView = inner
                return (inner, nil)
            },
            payload: payload,
            updateFn: nil,
            isIntrinsicSized: false,
            isSettingsView: true
        )

        let page = ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Plugin Header")
                pluginSettings
                Spacer()
            }
            .padding(16)
        }
        .frame(width: 260, height: 520)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 520),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: page)
        host.frame = NSRect(x: 0, y: 0, width: 260, height: 520)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        #expect(host.fittingSize.height > 0)
        #expect(capturedInnerView != nil)
        #expect((capturedInnerView?.frame.height ?? 0) >= 60, "Wrapped settings content should not collapse (got \(capturedInnerView?.frame.height ?? 0))")
        #expect((capturedInnerView?.frame.width ?? 0) <= 260, "Settings content should fit within the proposed column width (got \(capturedInnerView?.frame.width ?? 0))")
    }

    @Test("HostedPluginNSView with PurahClampedPluginContainerView hosting an NSHostingView lays out inside outer NSHostingView without AttributeGraph crash")
    @MainActor
    func testHostedDrawerViewWithNestedNSHostingViewDoesNotCrash() {
        let payload = PurahABIContextPayload(
            pluginId: "com.example.hydration",
            edge: "right",
            railWidth: 8,
            slotHeight: 160,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#38BDF8",
            storageDirectoryPath: "/tmp/hydration",
            theme: PurahABIThemeTokens.resolve(pack: BuiltInThemePacks.liquidNative, isDark: true)
        )

        let drawerBody = HostedPluginNSView(
            makeView: {
                let inner = NSHostingView(
                    rootView: VStack(alignment: .leading, spacing: 8) {
                        Text("Hydration Tracker")
                        Text("250ml logged")
                    }
                    .padding(12)
                )
                return (inner, nil)
            },
            payload: payload,
            updateFn: nil,
            isIntrinsicSized: false,
            isSettingsView: false
        )
        .frame(width: 290, height: 160)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 290, height: 160),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: drawerBody)
        host.frame = NSRect(x: 0, y: 0, width: 290, height: 160)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        #expect(host.fittingSize.height > 0)
    }

    @Test("Toggling external plugin Rail Display Mode triggers @Observable updates immediately and clears stale active drawers")
    @MainActor
    func testExternalPodDecomposedStateTriggersObservationAndClearsActiveDrawer() {
        let store = isolatedStore()
        let podId = "com.example.hydration.obs"
        let plugin = DynamicABIPodPlugin(
            manifest: manifest(id: podId),
            steppedItemsFn: { _ in nil }
        )
        store.registerCapabilityProvider(plugin)

        final class ObservationFlag: @unchecked Sendable {
            var triggered = false
        }
        let observedForward = ObservationFlag()
        withObservationTracking {
            _ = store.isPodDecomposed(podId)
        } onChange: {
            observedForward.triggered = true
        }

        // Simulate an open composite drawer, then switch to Stepped Chips.
        store.activeDrawerPodId = podId
        store.activeDrawerItemId = podId
        store.togglePodDecomposedIfNeeded(podId: podId, decomposed: true)

        #expect(observedForward.triggered, "externalDecomposedStates must be observable so PodSettingsPage and AmbientRailStripView refresh immediately without waiting for hover")
        #expect(store.isPodDecomposed(podId) == true)
        #expect(store.activeDrawerPodId == nil)
        #expect(store.activeDrawerItemId == nil)

        // Simulate an open "+N More" overview drawer, then switch back to Composite Bar.
        let observedBack = ObservationFlag()
        withObservationTracking {
            _ = store.isPodDecomposed(podId)
        } onChange: {
            observedBack.triggered = true
        }
        store.activeDrawerPodId = podId
        store.activeDrawerItemId = PurahPluginSubItem.moreItemsID(forPod: podId)
        store.togglePodDecomposedIfNeeded(podId: podId, decomposed: false)

        #expect(observedBack.triggered)
        #expect(store.isPodDecomposed(podId) == false)
        #expect(store.activeDrawerPodId == nil)
        #expect(store.activeDrawerItemId == nil)
    }

    @Test("Rail Display Mode segmented picker fits localized English labels without truncating below 190pt")
    @MainActor
    func testDisplayModeSegmentedPickerNaturalWidthExceedsOld190Cap() {
        LocalizationManager.shared.currentLanguage = .english
        let picker = PurahThemedSegmentedPicker(
            options: [false, true],
            selection: .constant(true),
            titleForOption: {
                $0
                    ? "podPage.displayMode.stepped".localized
                    : "podPage.displayMode.composite".localized
            }
        )
        .fixedSize(horizontal: true, vertical: false)

        let host = NSHostingView(rootView: picker)
        let size = host.fittingSize
        #expect(size.width > 190, "Natural width (\(size.width)) must exceed the old 190pt cap that truncated Composite Bar / Stepped Chips")
    }

    @Test("Short numeric header accessory badge keeps its intrinsic width beside a two-word plugin title")
    @MainActor
    func testShortHeaderAccessoryBadgeIsNotCrushedByLongPluginTitle() {
        let store = isolatedStore()
        let pod = store.pods[0]
        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 160,
            drawerWidth: 280,
            isExpanded: true,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
        let descriptor = PurahHeaderAccessoryDescriptor(text: "1150 / 2000", colorHex: "#38BDF8")
        let standaloneBadge = NSHostingView(
            rootView: PurahHostHeaderAccessoryView(descriptor: descriptor, context: context)
        )
        let fullBadgeWidth = standaloneBadge.fittingSize.width

        var measuredBadgeWidth: CGFloat = 0
        let headerRow = HStack(spacing: 6) {
            Image(systemName: "drop.fill").font(.caption)
            Text("Hydration Tracker")
                .font(.system(size: 11, weight: .bold))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            PurahHostHeaderAccessoryView(descriptor: descriptor, context: context)
                .background(GeometryReader { geo in
                    Color.clear.onAppear { measuredBadgeWidth = geo.size.width }
                })
            Spacer(minLength: 4)
            PurahHeaderGroup(showsSurface: true) {
                PurahHeaderButton(systemImage: "gearshape", help: "Settings") {}
                PurahPinButton(isPinned: false, tintColor: .blue, showsDisc: false) {}
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(width: 280, height: 26)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 26),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: headerRow)
        host.frame = NSRect(x: 0, y: 0, width: 280, height: 26)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        #expect(fullBadgeWidth > 40)
        #expect(measuredBadgeWidth >= fullBadgeWidth - 1.0, "Short badge should stay un-truncated (\(measuredBadgeWidth) vs intrinsic \(fullBadgeWidth))")
    }

    @Test("Stepped cards and +N More overview cards stay flush within the right-edge 580pt canvas")
    @MainActor
    func testSteppedCardsStayWithinRightEdgeCanvasBounds() {
        let store = isolatedStore()
        let podId = "com.example.hydration.bounds"
        let pod = SlotPod(
            id: podId,
            name: "Hydration Tracker",
            systemIcon: "drop.fill",
            edge: .right,
            range: NormalizedRange(start: 0.4, length: 0.25),
            ambientStyle: .ghostDot,
            preferredZone: .goldenAction,
            ergonomicWeight: 40,
            minLength: 0.12,
            isEnabled: true,
            drawerWidth: 290
        )
        let probe = SteppedBoundsProbe()
        let plugin = StubSteppedBoundsPlugin(podId: podId, probe: probe)
        store.registerCapabilityProvider(plugin)

        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 160,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        // LiquidDrawerBackgroundModifier renders a non-interactive cached outer-shadow halo
        // padded by up to 64pt around all four sides of the card. On macOS 15 SwiftUI, that
        // decorative Image(decorative: cgImage) materializes as an AppKit drawing NSView whose
        // bounds extend symmetrically past both vertical and horizontal card edges (580 + 64 = 644).
        // Separate real layout/interactive/chrome views (strictly <= 580.5) from that decorative
        // outer-shadow halo (strictly <= 580.5 + 64.0).
        func isOuterShadowBackdrop(_ view: NSView, rectInRoot: NSRect, rootBounds: NSRect) -> Bool {
            guard view !== view.window?.contentView else { return false }
            if view is NSControl || view is NSScrollView || view is NSVisualEffectView {
                return false
            }
            if String(describing: type(of: view)).contains("ContextMenu") {
                return false
            }
            return rectInRoot.minY < -0.5 || rectInRoot.maxY > rootBounds.height + 0.5
        }

        func maxDescendantX(in root: NSView, view: NSView, includeOuterShadow: Bool) -> CGFloat {
            let rect = view.convert(view.bounds, to: root)
            var best: CGFloat = 0
            if includeOuterShadow || !isOuterShadowBackdrop(view, rectInRoot: rect, rootBounds: root.bounds) {
                best = rect.maxX
            }
            for sub in view.subviews {
                best = max(best, maxDescendantX(in: root, view: sub, includeOuterShadow: includeOuterShadow))
            }
            return best
        }

        // Case 1: Expanded stepped chip with intrinsic row accessory (+100)
        store.activeDrawerPodId = podId
        store.activeDrawerItemId = "sip"
        let steppedView = SteppedRailContainerView(
            plugin: plugin,
            pod: pod,
            context: context,
            totalHeight: 160,
            edge: .right,
            store: store,
            startY: 200,
            screenHeight: 800
        )
        .frame(width: 580, height: 160, alignment: .topTrailing)
        .coordinateSpace(name: "rightEdgeBoundsCanvas")

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 160),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: steppedView)
        host.frame = NSRect(x: 0, y: 0, width: 580, height: 160)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let sipContentMaxX = maxDescendantX(in: host, view: host, includeOuterShadow: false)
        let sipVisualMaxX = maxDescendantX(in: host, view: host, includeOuterShadow: true)
        #expect(sipContentMaxX <= 580.5, "Stepped chip must not overflow right edge of 580pt canvas (got maxX=\(sipContentMaxX))")
        #expect(sipVisualMaxX <= 580.5 + 64.0, "Stepped chip visual backdrop must stay within 64pt outer-shadow cap (got maxX=\(sipVisualMaxX))")
        if probe.accessoryFrame.width > 0 {
            #expect(probe.accessoryFrame.minX >= -0.5 && probe.accessoryFrame.maxX <= 580.5, "Stepped accessory must stay inside 580pt canvas (got \(probe.accessoryFrame))")
        }

        // Case 2: Expanded "+N More" overview card
        store.activeDrawerItemId = PurahPluginSubItem.moreItemsID(forPod: podId)
        let overviewHost = NSHostingView(
            rootView: SteppedRailContainerView(
                plugin: plugin,
                pod: pod,
                context: context,
                totalHeight: 160,
                edge: .right,
                store: store,
                startY: 200,
                screenHeight: 800
            )
            .frame(width: 580, height: 160, alignment: .topTrailing)
            .coordinateSpace(name: "rightEdgeBoundsCanvas")
        )
        overviewHost.frame = NSRect(x: 0, y: 0, width: 580, height: 160)
        window.contentView = overviewHost
        overviewHost.layoutSubtreeIfNeeded()
        let overviewContentMaxX = maxDescendantX(in: overviewHost, view: overviewHost, includeOuterShadow: false)
        let overviewVisualMaxX = maxDescendantX(in: overviewHost, view: overviewHost, includeOuterShadow: true)
        #expect(overviewContentMaxX <= 580.5, "+N More overview card must not overflow right edge of 580pt canvas (got maxX=\(overviewContentMaxX))")
        #expect(overviewVisualMaxX <= 580.5 + 64.0, "+N More overview visual backdrop must stay within 64pt outer-shadow cap (got maxX=\(overviewVisualMaxX))")
        if probe.overviewFrame.width > 0 {
            #expect(probe.overviewFrame.minX >= -0.5 && probe.overviewFrame.maxX <= 580.5, "+N More overview content must stay inside 580pt canvas (got \(probe.overviewFrame))")
        }
    }

    @Test("PurahClampedPluginContainerView does not stretch a plugin ScrollView(.vertical) past the viewport, while still scrolling oversized plain VStacks")
    @MainActor
    func testClampedPluginContainerHandlesNestedScrollViewWithoutDeadlock() async throws {
        let payload = PurahABIContextPayload(
            pluginId: "com.example.hydration.scroll",
            edge: "right",
            railWidth: 8,
            slotHeight: 96,
            drawerWidth: 260,
            isExpanded: true,
            isPinned: false,
            isDark: true,
            accentColorHex: "#38BDF8",
            storageDirectoryPath: "/tmp/hydration",
            theme: PurahABIThemeTokens.resolve(pack: BuiltInThemePacks.liquidNative, isDark: true)
        )

        // 1. Plugin returning a SwiftUI ScrollView(.vertical, showsIndicators: false)
        //    with 3 tall rows (~170pt total) inside a 96pt viewport (the +3 More case).
        var scrollingInner: NSView?
        let scrollingHosted = HostedPluginNSView(
            makeView: {
                let inner = NSHostingView(
                    rootView: ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Glass 250 ml").frame(maxWidth: .infinity, minHeight: 46)
                            Text("Bottle 500 ml").frame(maxWidth: .infinity, minHeight: 46)
                            Text("Pitcher 750 ml").frame(maxWidth: .infinity, minHeight: 46)
                        }
                    }
                )
                scrollingInner = inner
                return (inner, nil)
            },
            payload: payload,
            updateFn: nil,
            isIntrinsicSized: false,
            isSettingsView: false
        )
        .frame(width: 260, height: 96)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 96),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: scrollingHosted)
        host.frame = NSRect(x: 0, y: 0, width: 260, height: 96)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Allow the one-shot async scroll-view recheck to run if SwiftUI materialized
        // its internal NSScrollView during the first layout pass.
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()

        let innerView = try #require(scrollingInner)
        #expect(
            innerView.frame.height <= 97,
            "Hosted plugin ScrollView must be bounded to viewport height (96pt) instead of stretched to full content height (got \(innerView.frame.height))"
        )

        func findScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView { return sv }
            for sub in view.subviews {
                if let found = findScrollView(in: sub) { return found }
            }
            return nil
        }
        let nestedSV = try #require(findScrollView(in: innerView))
        let docH = nestedSV.documentView?.frame.height ?? 0
        #expect(
            docH > nestedSV.contentView.bounds.height + 20,
            "Inner SwiftUI ScrollView must retain real vertical scroll travel (docH=\(docH), clipH=\(nestedSV.contentView.bounds.height))"
        )

        // 2. Plugin returning a non-scrolling plain VStack taller than 96pt must still
        //    stretch inside the outer PurahClampedPluginContainerView NSScrollView so it scrolls.
        var plainInner: NSView?
        let plainHosted = HostedPluginNSView(
            makeView: {
                let inner = NSHostingView(
                    rootView: VStack(alignment: .leading, spacing: 6) {
                        Text("Row 1").frame(maxWidth: .infinity, minHeight: 46)
                        Text("Row 2").frame(maxWidth: .infinity, minHeight: 46)
                        Text("Row 3").frame(maxWidth: .infinity, minHeight: 46)
                    }
                )
                plainInner = inner
                return (inner, nil)
            },
            payload: payload,
            updateFn: nil,
            isIntrinsicSized: false,
            isSettingsView: false
        )
        .frame(width: 260, height: 96)

        let plainHost = NSHostingView(rootView: plainHosted)
        plainHost.frame = NSRect(x: 0, y: 0, width: 260, height: 96)
        window.contentView = plainHost
        plainHost.layoutSubtreeIfNeeded()

        let plainView = try #require(plainInner)
        #expect(
            plainView.frame.height > 120,
            "Oversized non-scrolling plain VStack should expand inside outer NSScrollView so it remains scrollable (got \(plainView.frame.height))"
        )
    }

    @Test("Pending post-restart external plugin load persists to isolated defaults and consumes once to prevent loops")
    @MainActor
    func testPendingRestartLoadPersistsAndConsumesOnce() {
        let suite = TestDefaults.uniqueName("test_pending_restart_load")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let loader = PluginDynamicLoader(userDefaults: defaults)
        #expect(loader.consumePendingLoadOnNextLaunch() == nil)

        loader.schedulePendingLoadOnNextLaunch(
            dylibPath: "/tmp/plugins/libHydrationTracker.dylib",
            packagePath: "/tmp/plugins/hydration-tracker"
        )

        // Fresh loader instance (simulating next app launch) consumes it exactly once.
        let relaunchedLoader = PluginDynamicLoader(userDefaults: defaults)
        let consumed = relaunchedLoader.consumePendingLoadOnNextLaunch()
        #expect(consumed == PendingExternalPluginLoad(
            dylibPath: "/tmp/plugins/libHydrationTracker.dylib",
            packagePath: "/tmp/plugins/hydration-tracker"
        ))
        #expect(relaunchedLoader.consumePendingLoadOnNextLaunch() == nil)

        // Verify relaunch script waits on current PID and safely quotes paths with spaces/apostrophes.
        let script = PluginDynamicLoader.relaunchShellScript(
            pid: 4242,
            bundlePath: "/Applications/Purah's Build/Purah.app"
        )
        #expect(script.contains("pid=4242"))
        #expect(script.contains("kill -0 \"$pid\""))
        #expect(script.contains("open '/Applications/Purah'\\''s Build/Purah.app'"))
    }

    // MARK: - Hover-only alert acknowledgment

    /// Hover is now the only acknowledgment path: activating a drawer quiets
    /// the alert, and there is no setting that can turn that off.
    @Test("Activating a drawer always acknowledges its pod's alerts")
    func testActivateDrawerAcknowledges() {
        let store = isolatedStore()
        store.pods.append(store.pods.first { $0.id == "calendar" } ?? SlotPod(
            id: "calendar", name: "Calendar", systemIcon: "calendar", edge: .right,
            range: NormalizedRange(start: 0, length: 0.2), ambientStyle: .ghostDot,
            preferredZone: .glance, ergonomicWeight: 35, minLength: 0.2, isEnabled: true
        ))
        store.acknowledgedAlertIds.removeAll()

        store.activateDrawer(podId: "calendar", itemId: "calendar-event-1")

        // `acknowledgeAllAlerts(forPodId:)` records the pod-level ack; the
        // item-level ack is recorded too.
        #expect(store.isAlertAcknowledged(id: "calendar-event-1"))
    }
}

@MainActor
private final class SteppedBoundsProbe {
    var accessoryFrame: CGRect = .zero
    var overviewFrame: CGRect = .zero
}

@MainActor
private struct StubSteppedBoundsPlugin: PurahPodPlugin {
    let manifest: PurahPluginManifest
    let probe: SteppedBoundsProbe

    init(podId: String, probe: SteppedBoundsProbe) {
        self.probe = probe
        self.manifest = PurahPluginManifest(
            id: podId,
            displayName: "Hydration Tracker",
            systemIcon: "drop.fill",
            description: "Hydration",
            defaultEdge: .right,
            preferredZone: .goldenAction,
            defaultColorHex: "#38BDF8",
            defaultDrawerWidth: 290
        )
    }

    var supportedDrawerModes: Set<PurahDrawerMode> { [.composite, .stepped] }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool { true }

    func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        PurahDecomposedPolicy(maxRailItems: 2, minChipHeight: 36, maxChipHeight: 160, spacing: 2.5, overflowStrategy: .smartFold)
    }

    func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        [
            PurahPluginSubItem(id: "sip", title: "Sip", subtitle: "+100 ml", systemIcon: "drop.fill", badge: "100"),
            PurahPluginSubItem(id: "glass", title: "Glass", subtitle: "+250 ml", systemIcon: "cup.and.saucer.fill", badge: "250"),
            PurahPluginSubItem(id: "bottle", title: "Bottle", subtitle: "+500 ml", systemIcon: "waterbottle.fill", badge: "500"),
            PurahPluginSubItem(id: "undo", title: "Undo", subtitle: "-100 ml", systemIcon: "arrow.uturn.backward")
        ]
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int { 4 }

    func makeRailBarView(context: PurahPluginContext) -> AnyView {
        AnyView(Color.blue)
    }

    func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(Text("Hydration"))
    }

    func makeSteppedRowAccessory(subItemId: String, context: PurahPluginContext) -> AnyView? {
        let probe = self.probe
        return AnyView(
            Button("+100") {}
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(GeometryReader { geo in
                    Color.clear.onAppear {
                        probe.accessoryFrame = geo.frame(in: .named("rightEdgeBoundsCanvas"))
                    }
                })
        )
    }

    func makeOverviewDrawerContent(context: PurahPluginContext) -> AnyView? {
        let probe = self.probe
        return AnyView(
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("Glass"); Spacer(); Text("250 ml") }
                HStack { Text("Bottle"); Spacer(); Text("500 ml") }
                HStack { Text("Undo"); Spacer(); Text("-100 ml") }
            }
            .background(GeometryReader { geo in
                Color.clear.onAppear {
                    probe.overviewFrame = geo.frame(in: .named("rightEdgeBoundsCanvas"))
                }
            })
        )
    }
}
