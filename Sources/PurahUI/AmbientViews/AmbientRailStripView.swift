// Sources/PurahUI/AmbientViews/AmbientRailStripView.swift
import SwiftUI
import AppKit
import PurahCore

public struct AmbientRailStripView: View {
    public let edge: MountEdge
    public let store: PurahWorkspaceStore
    @State private var dropdownPanelFrames: [CGRect] = []
    @State private var hostWindowRef = AmbientRailStripWindowReference()
    @State private var dropTargetedPodId: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var barW: CGFloat {
        if store.isOnboardingGuideActive && store.onboardingStep == .feelTheEdge {
            return max(CGFloat(store.railBarWidth), 7.0)
        }
        return CGFloat(store.railBarWidth)
    }

    public init(edge: MountEdge, store: PurahWorkspaceStore) {
        self.edge = edge
        self.store = store
    }

    public var body: some View {
        GeometryReader { geo in
            let totalHeight = geo.size.height
            if store.isLiveRailEditingMode
                && !store.isRehearsingBreathingInSculptor
                && !store.isOnboardingGuideShowingAmbientRail {
                LiveRailSculptorStripView(edge: edge, store: store, totalHeight: totalHeight)
            } else {
                let layoutItems = store.resolvedPhysicalLayout(for: edge, totalHeight: Double(totalHeight))
                let pages = store.paginatedPods(for: edge, totalHeight: Double(totalHeight))
                let pageCount = pages.count
                let currentPage = min(max(store.currentRailPage(for: edge), 0), max(pageCount - 1, 0))
                ZStack(alignment: edge == .left ? .topLeading : .topTrailing) {
                // Top & Bottom Hover Portals when multiple pages exist (avoiding 20pt macOS Hot Corners)
                if pageCount > 1 {
                    RailPagePortalOverlay(
                        edge: edge,
                        store: store,
                        palette: palette,
                        currentPage: currentPage,
                        pageCount: pageCount,
                        barWidth: barW,
                        totalHeight: totalHeight
                    )
                }

                let isBreathing = store.isBreathingActive(for: edge, totalHeight: Double(totalHeight))

                // Active slot pods mounted with strict non-overlapping physical positions
                ForEach(layoutItems) { item in
                    PluginRailPodSlotView(
                        edge: edge,
                        store: store,
                        item: item,
                        layoutItems: layoutItems,
                        totalHeight: totalHeight,
                        isBreathing: isBreathing,
                        slotWidth: geo.size.width
                    )
                }
            }
            .frame(height: totalHeight, alignment: .top)
            .frame(width: geo.size.width, height: totalHeight, alignment: edge == .left ? .topLeading : .topTrailing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .left ? .leading : .trailing)
        .fontDesign(PurahSurfaceTokens(colorScheme: colorScheme).fontDesign)
        .tint(PurahSurfaceTokens(colorScheme: colorScheme).primaryAccent)
        .ignoresSafeArea()
        .background(AmbientRailWindowReader { window in
            hostWindowRef.window = window
            updateDropdownScreenFrame()
        })
        .onPreferenceChange(InDrawerDropdownPanelFramesPreferenceKey.self) { frames in
            dropdownPanelFrames = frames
            updateDropdownScreenFrame()
        }
        .onChange(of: store.activeDrawerPodId != nil || store.activeDrawerItemId != nil || !store.pinnedDrawerItemIds.isEmpty) { _, hasVisible in
            PurahDrawerChromeImageCache.shared.noteDrawerPresence(hasVisibleDrawer: hasVisible)
        }
        .onDisappear {
            store.activeDropdownScreenFrame = nil
        }
    }

    private func updateDropdownScreenFrame() {
        guard let frame = InDrawerDropdownFrameMath.union(of: dropdownPanelFrames),
              let window = hostWindowRef.window,
              let contentView = window.contentView else {
            store.activeDropdownScreenFrame = nil
            return
        }

        let windowRect = InDrawerDropdownFrameMath.windowRect(
            fromGlobalTopLeft: frame,
            in: contentView
        )
        store.activeDropdownScreenFrame = window.convertToScreen(windowRect)
            .insetBy(dx: -4, dy: -4)
    }

    private func makeContext(for pod: SlotPod, totalHeight: CGFloat, isActive: Bool, isPinned: Bool, railWidth: CGFloat) -> PurahPluginContext {
        let color = palette.podColor(for: pod.id, store: store)
        let slotH = max(totalHeight, 36.0)
        let alertStyle = PluginRegistry.shared.plugin(for: pod.id).map {
            store.resolvedAlertStyle(declared: $0.alertStyle(store: store), podId: pod.id)
        } ?? .subtleGlow

        return PurahPluginContext(
            pod: pod,
            edge: edge,
            railWidth: railWidth,
            slotHeight: slotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            isExpanded: isActive,
            isPinned: isPinned,
            accentColor: color,
            palette: palette,
            store: store,
            requestExpand: {
                store.activateDrawer(podId: pod.id)
            },
            requestDismiss: {
                withAnimation(PurahMotionPolicy.drawerExit) {
                    if store.activeDrawerItemId == pod.id || store.activeDrawerPodId == pod.id {
                        store.dismissActiveDrawer()
                    } else {
                        if store.hoveredPodId == pod.id {
                            store.hoveredPodId = nil
                        }
                        store.onDismissPreviewPanel?()
                        store.activePreviewScreenFrame = nil
                        store.activeDropdownScreenFrame = nil
                        store.invalidateLayoutCache()
                    }
                }
            },
            togglePin: {
                withAnimation(PurahMotionPolicy.buttonPop) {
                    store.togglePinItem(id: pod.id)
                }
            },
            alertStyle: alertStyle
        )
    }

    private var drawerShape: UnevenRoundedRectangle {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        return PurahDrawerShape.composite(
            edge: edge,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )
    }

    private var drawerTransition: AnyTransition {
        let edgeDirection: Edge = (edge == .right) ? .trailing : .leading
        return .asymmetric(
            insertion: .move(edge: edgeDirection),
            removal: .move(edge: edgeDirection)
        )
    }

    // MARK: - Plugin Pod Alert Helpers
    private func isPluginPodAlerting(plugin: any PurahPodPlugin, pod: SlotPod, context: PurahPluginContext) -> Bool {
        guard store.isAlertChannelEnabled(.railEffect, forPodId: pod.id) else { return false }
        // A working pod already shows the sweep; a second, unrelated pulse on
        // top of it says "look at me" while the plugin is mid-task, which is
        // exactly when the person is least able to look.
        guard plugin.activity(store: store) != .working else { return false }
        if store.isPodAlerting(podId: pod.id) {
            return true
        }
        let items = plugin.steppedItems(context: context)
        if items.contains(where: { $0.state == .alerting && !store.isAlertAcknowledged(id: $0.id) }) {
            return true
        }
        return false
    }

    /// Opening the drawer is the acknowledgment. Nothing else needs to ask
    /// the person whether they saw the alert.
    private func acknowledgePluginPodAlerts(plugin: any PurahPodPlugin, pod: SlotPod, context: PurahPluginContext) {
        store.acknowledgeAllAlerts(forPodId: pod.id)
        for sub in plugin.steppedItems(context: context) where sub.state == .alerting {
            context.acknowledgeAlert(sub.id)
        }
        plugin.acknowledgeAllAlerts(context: context)
    }

    // MARK: - Plugin Pod Rendering
    @ViewBuilder
    private func renderPluginPod(
        plugin: any PurahPodPlugin,
        pod: SlotPod,
        barHeight: CGFloat,
        drawerHeight: CGFloat,
        drawerOffsetY: CGFloat,
        shouldShowDrawer: Bool,
        railWidth: CGFloat,
        isThisPodActive: Bool
    ) -> some View {
        let isPinned = store.isItemPinned(id: pod.id)
        let isActive = shouldShowDrawer
        let barSlotH = max(barHeight, 22.0)
        let drawerSlotH = max(drawerHeight, 36.0)
        let resolvedAlertStyle = store.resolvedAlertStyle(
            declared: plugin.alertStyle(store: store),
            podId: pod.id
        )
        let color = plugin.dynamicBarColor(context: PurahPluginContext(
            pod: pod, edge: edge, railWidth: railWidth, slotHeight: barSlotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id), isExpanded: isActive,
            isPinned: isPinned, accentColor: palette.podColor(for: pod.id, store: store),
            palette: palette, store: store, requestExpand: {}, requestDismiss: {}, togglePin: {},
            alertStyle: resolvedAlertStyle
        )) ?? palette.podColor(for: pod.id, store: store)

        let barContext = PurahPluginContext(
            pod: pod,
            edge: edge,
            railWidth: railWidth,
            slotHeight: barSlotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            isExpanded: isActive,
            isPinned: isPinned,
            accentColor: color,
            palette: palette,
            store: store,
            requestExpand: {
                store.activateDrawer(podId: pod.id)
            },
            requestDismiss: {
                withAnimation(PurahMotionPolicy.drawerExit) {
                    if store.activeDrawerItemId == pod.id || store.activeDrawerPodId == pod.id {
                        store.dismissActiveDrawer()
                    } else {
                        if store.hoveredPodId == pod.id {
                            store.hoveredPodId = nil
                        }
                        store.onDismissPreviewPanel?()
                        store.activePreviewScreenFrame = nil
                        store.activeDropdownScreenFrame = nil
                        store.invalidateLayoutCache()
                    }
                }
            },
            togglePin: {
                withAnimation(PurahMotionPolicy.buttonPop) {
                    store.togglePinItem(id: pod.id)
                }
            },
            alertStyle: resolvedAlertStyle
        )

        let drawerContext = PurahPluginContext(
            pod: pod,
            edge: edge,
            railWidth: railWidth,
            slotHeight: drawerSlotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            isExpanded: isActive,
            isPinned: isPinned,
            accentColor: color,
            palette: palette,
            store: store,
            requestExpand: barContext.requestExpand,
            requestDismiss: barContext.requestDismiss,
            togglePin: barContext.togglePin,
            alertStyle: resolvedAlertStyle
        )

        let isPodAlerting = isPluginPodAlerting(plugin: plugin, pod: pod, context: barContext)
        let podActivity = plugin.activity(store: store)

        ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
            PurahHostRailBarView(
                descriptor: plugin.railBarDescriptor(context: barContext),
                context: barContext
            )
                .frame(width: railWidth, height: barSlotH)
                .dynamicActivitySweep(
                    isWorking: podActivity == .working,
                    baseWidth: railWidth
                )
                .dynamicAttentionBeacon(
                    isAlerting: isPodAlerting,
                    edge: edge,
                    baseWidth: railWidth,
                    color: color,
                    alertStyle: resolvedAlertStyle,
                    haloLimit: PurahRailCanvas.haloLimit(baseWidth: railWidth)
                )
                .shadow(color: isThisPodActive ? color.opacity(0.6) : .clear, radius: isThisPodActive ? 6 : 0)
                .contentShape(Rectangle())
                // The rail bar is an icon-only, gesture-driven target; without
                // an explicit element VoiceOver reads nothing and cannot
                // activate it.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(pod.name)
                .accessibilityValue(isThisPodActive ? "Expanded" : "Collapsed")
                .accessibilityHint("Open \(pod.name) drawer")
                .accessibilityAddTraits(isThisPodActive ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction {
                    plugin.onRailBarTap(subItemId: nil, context: barContext)
                }
                .onTapGesture {
                    plugin.onRailBarTap(subItemId: nil, context: barContext)
                }
                .frame(
                    width: store.isRailDragInteractive(on: edge) ? max(railWidth, 28.0) : railWidth,
                    height: barSlotH,
                    alignment: edge == .right ? .trailing : .leading
                )
                .contentShape(Rectangle())
                .modifier(PurahDropIngestionModifier(
                    types: plugin.supportedDropTypes,
                    isTargeted: Binding(
                        get: { dropTargetedPodId == pod.id },
                        set: { targeted in
                            withAnimation(PurahMotionPolicy.hover) {
                                if targeted {
                                    dropTargetedPodId = pod.id
                                } else if dropTargetedPodId == pod.id {
                                    dropTargetedPodId = nil
                                }
                            }
                        }
                    )
                ) { providers in
                    plugin.onDrop(providers: providers, context: drawerContext)
                })

            if !isActive,
               dropTargetedPodId == pod.id,
               let badge = PurahHandoffRouter.dragIntentBadge(for: plugin) {
                PurahRailDropIntentBadgeView(badge: badge, accentColor: color, edge: edge)
                    .padding(edge == .left ? .leading : .trailing, railWidth + 8)
                    .frame(height: barSlotH, alignment: .center)
            }

            if isActive {
                pluginDrawerCard(plugin: plugin, pod: pod, context: drawerContext, totalHeight: drawerSlotH)
                    .offset(y: drawerOffsetY)
                    .transition(drawerTransition)
                    .onAppear {
                        acknowledgePluginPodAlerts(plugin: plugin, pod: pod, context: barContext)
                    }
            }
        }
        .frame(maxWidth: .infinity, minHeight: barSlotH, maxHeight: barSlotH, alignment: edge == .right ? .topTrailing : .topLeading)
    }

    @ViewBuilder
    private func pluginDrawerCard(plugin: any PurahPodPlugin, pod: SlotPod, context: PurahPluginContext, totalHeight: CGFloat) -> some View {
        let color = context.accentColor
        let inkColor = color.adaptiveInk(for: colorScheme)
        let isPinned = context.isPinned
        let padV = min(
            CGFloat(PurahSurfaceTokens(colorScheme: colorScheme).geometry.drawerPadding),
            max(6, totalHeight * 0.12)
        )
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: plugin.manifest.systemIcon)
                    .foregroundColor(inkColor)
                    .font(.caption)
                Text(plugin.manifest.displayName)
                    .font(PurahSurfaceTokens(colorScheme: colorScheme).displayFont(size: 11, weight: .bold))
                    .tracking(PurahSurfaceTokens(colorScheme: colorScheme).titleTracking)
                    .foregroundColor(PurahSurfaceTokens(colorScheme: colorScheme).hudPrimaryInk)
                    // A drawer header is one row. With a long accessory (a note
                    // filename) this used to wrap onto a second line and squeeze
                    // the card; the title keeps its room and the accessory
                    // truncates instead.
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if let accessory = plugin.makeHeaderAccessoryView(context: context) {
                    accessory
                }

                Spacer(minLength: 4)

                // Every drawer's controls — whatever the plugin contributes,
                // then the host's own gear and pin — sit on one faint plate.
                // It reads as a single control surface instead of loose glyphs
                // floating at the card's edge.
                PurahHeaderGroup(showsSurface: true) {
                    if let trailing = plugin.makeHeaderTrailingView(context: context) {
                        trailing
                        PurahHeaderDivider()
                    }

                    PurahHeaderButton(
                        systemImage: "gearshape",
                        help: String(format: "help.openSettingsNamed".localized, plugin.manifest.displayName)
                    ) {
                        store.openPluginSettings(id: pod.id)
                    }

                    pinButton(id: pod.id, isPinned: isPinned, color: color)
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)
            }
            .frame(height: 22)
            .zIndex(1)

            plugin.makeDrawerView(context: context)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
        .padding(.leading, edge == .left ? 12 : 14)
        .padding(.trailing, edge == .left ? 14 : 12)
        .padding(.vertical, padV)
        .frame(
            width: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            height: totalHeight,
            alignment: edge == .left ? .topLeading : .topTrailing
        )
        .clipped()
        .liquidDrawerBackground(shape: drawerShape, accentColor: color)
        .purahDropIngestion(
            types: (!plugin.handoffTargets.isEmpty && pod.id != "shelf" && pod.id != "ai")
                ? plugin.supportedDropTypes
                : [],
            onDrop: { providers in
                plugin.onDrop(providers: providers, context: context)
            }
        )
        .purahContextMenu(
            PurahContextMenuBuilder.hostEntries(
                pluginActions: plugin.contextMenuActions(subItemId: nil, context: context),
                displayName: plugin.manifest.displayName,
                isPinned: isPinned,
                pinTarget: .drawer,
                onConfigure: { store.openPluginSettings(id: pod.id) },
                onTogglePin: { store.togglePinItem(id: pod.id) },
                onUnmount: { store.togglePodEnabled(id: pod.id) }
            ),
            store: store,
            isFallbackHostMenu: true
        )
    }

    @ViewBuilder
    private func genericRailBar(pod: SlotPod, totalHeight: CGFloat, railWidth: CGFloat, isThisPodActive: Bool) -> some View {
        let color = palette.podColor(for: pod.id, store: store)
        RoundedRectangle(cornerRadius: 3.5)
            .fill(color.opacity(0.5))
            .frame(width: railWidth, height: totalHeight)
            .shadow(color: isThisPodActive ? color.opacity(0.6) : .clear, radius: isThisPodActive ? 6 : 0)
    }

    private func pinButton(id: String, isPinned: Bool, color: Color) -> some View {
        PurahPinButton(isPinned: isPinned, tintColor: color, showsDisc: false) {
            store.togglePinItem(id: id)
        }
    }
}

/// One physical rail slot. Keeping every store-backed pod lookup here means a
/// plugin state change (the 1Hz Vitals tick included) re-renders its own pod
/// instead of the whole rail container.
private struct PluginRailPodSlotView: View {
    let edge: MountEdge
    let store: PurahWorkspaceStore
    let item: ResolvedPodLayoutItem
    let layoutItems: [ResolvedPodLayoutItem]
    let totalHeight: CGFloat
    let isBreathing: Bool
    let slotWidth: CGFloat

    @State private var isDropTargeted: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var barW: CGFloat {
        if store.isOnboardingGuideActive && store.onboardingStep == .feelTheEdge {
            return max(CGFloat(store.railBarWidth), 7.0)
        }
        return CGFloat(store.railBarWidth)
    }

    var body: some View {
        let pod = item.pod
        let spanH = CGFloat(item.spanH)
        let startY = CGFloat(item.startY)
        let drawerStartY = CGFloat(item.drawerStartY)
        let drawerSpanH = CGFloat(item.drawerSpanH)
        let isSharedMajorSubBar = item.isSharedMajorSubBar
        let shouldShowDrawer = store.shouldRenderDrawer(for: item, in: layoutItems)
        let isThisPodActive = shouldShowDrawer
            || store.hoveredPodId == pod.id
            || store.activePod?.id == pod.id
            || store.isItemPinned(id: pod.id)
            || store.capabilityProvider(for: pod.id)?.hasPinnedChild(store: store) == true
        let activeBarW: CGFloat = (isBreathing && isThisPodActive) ? (barW + 2.5) : barW
        let isPinned = store.isItemPinned(id: pod.id)
        let isActive = shouldShowDrawer
        let context = makeContext(
            for: pod,
            totalHeight: spanH,
            isActive: isActive,
            isPinned: isPinned,
            railWidth: activeBarW
        )

        let isDecomposedSlot: Bool = {
            guard !isSharedMajorSubBar,
                  let plugin = PluginRegistry.shared.plugin(for: pod.id),
                  plugin.supportedDrawerModes.contains(.stepped),
                  store.isPodDecomposed(pod.id) else {
                return false
            }
            return !plugin.steppedItems(context: context).isEmpty
        }()

        VStack(alignment: edge == .left ? .leading : .trailing, spacing: 0) {
            if let plugin = PluginRegistry.shared.plugin(for: pod.id) {
                if isDecomposedSlot {
                    SteppedRailContainerView(
                        plugin: plugin,
                        pod: pod,
                        context: context,
                        totalHeight: spanH,
                        edge: edge,
                        store: store,
                        startY: startY,
                        screenHeight: totalHeight
                    )
                    .transition(.identity)
                } else {
                    renderPluginPod(
                        plugin: plugin,
                        pod: pod,
                        barHeight: spanH,
                        drawerHeight: drawerSpanH,
                        drawerOffsetY: drawerStartY - startY,
                        shouldShowDrawer: shouldShowDrawer,
                        railWidth: activeBarW,
                        isThisPodActive: isThisPodActive
                    )
                    .transition(.identity)
                }
            } else {
                genericRailBar(pod: pod, totalHeight: spanH, railWidth: activeBarW, isThisPodActive: isThisPodActive)
            }
        }
        .frame(height: spanH, alignment: .top)
        .opacity(isBreathing && store.activePod != nil && !isThisPodActive ? 0.65 : 1.0)
        .offset(y: startY)
        .zIndex(shouldShowDrawer ? 120 : (isThisPodActive ? 100 : 1))
        .animation(nil, value: isDecomposedSlot)
        .frame(width: slotWidth, alignment: edge == .left ? .topLeading : .topTrailing)
    }

    private func makeContext(
        for pod: SlotPod,
        totalHeight: CGFloat,
        isActive: Bool,
        isPinned: Bool,
        railWidth: CGFloat
    ) -> PurahPluginContext {
        let color = palette.podColor(for: pod.id, store: store)
        let slotH = max(totalHeight, 36.0)
        let alertStyle = PluginRegistry.shared.plugin(for: pod.id).map {
            store.resolvedAlertStyle(declared: $0.alertStyle(store: store), podId: pod.id)
        } ?? .subtleGlow

        return PurahPluginContext(
            pod: pod,
            edge: edge,
            railWidth: railWidth,
            slotHeight: slotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            isExpanded: isActive,
            isPinned: isPinned,
            accentColor: color,
            palette: palette,
            store: store,
            requestExpand: {
                store.activateDrawer(podId: pod.id)
            },
            requestDismiss: {
                withAnimation(PurahMotionPolicy.drawerExit) {
                    if store.activeDrawerItemId == pod.id || store.activeDrawerPodId == pod.id {
                        store.dismissActiveDrawer()
                    } else {
                        if store.hoveredPodId == pod.id {
                            store.hoveredPodId = nil
                        }
                        store.onDismissPreviewPanel?()
                        store.activePreviewScreenFrame = nil
                        store.activeDropdownScreenFrame = nil
                        store.invalidateLayoutCache()
                    }
                }
            },
            togglePin: {
                withAnimation(PurahMotionPolicy.buttonPop) {
                    store.togglePinItem(id: pod.id)
                }
            },
            alertStyle: alertStyle
        )
    }

    private var drawerShape: UnevenRoundedRectangle {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        return PurahDrawerShape.composite(
            edge: edge,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )
    }

    private var drawerTransition: AnyTransition {
        let edgeDirection: Edge = (edge == .right) ? .trailing : .leading
        return .asymmetric(
            insertion: .move(edge: edgeDirection),
            removal: .move(edge: edgeDirection)
        )
    }

    private func isPluginPodAlerting(
        plugin: any PurahPodPlugin,
        pod: SlotPod,
        context: PurahPluginContext
    ) -> Bool {
        guard store.isAlertMasterEnabled,
              store.isAlertChannelEnabled(.railEffect, forPodId: pod.id) else { return false }
        guard plugin.activity(store: store) != .working else { return false }
        if store.isPodAlerting(podId: pod.id) {
            return true
        }
        guard plugin.supportedDrawerModes.contains(.stepped) else { return false }
        let items = plugin.steppedItems(context: context)
        if items.contains(where: { $0.state == .alerting && !store.isAlertAcknowledged(id: $0.id) }) {
            return true
        }
        return false
    }

    private func acknowledgePluginPodAlerts(
        plugin: any PurahPodPlugin,
        pod: SlotPod,
        context: PurahPluginContext
    ) {
        store.acknowledgeAllAlerts(forPodId: pod.id)
        for sub in plugin.steppedItems(context: context) where sub.state == .alerting {
            context.acknowledgeAlert(sub.id)
        }
        plugin.acknowledgeAllAlerts(context: context)
    }

    @ViewBuilder
    private func renderPluginPod(
        plugin: any PurahPodPlugin,
        pod: SlotPod,
        barHeight: CGFloat,
        drawerHeight: CGFloat,
        drawerOffsetY: CGFloat,
        shouldShowDrawer: Bool,
        railWidth: CGFloat,
        isThisPodActive: Bool
    ) -> some View {
        let isPinned = store.isItemPinned(id: pod.id)
        let isActive = shouldShowDrawer
        let barSlotH = max(barHeight, 22.0)
        let drawerSlotH = max(drawerHeight, 36.0)
        let resolvedAlertStyle = store.resolvedAlertStyle(
            declared: plugin.alertStyle(store: store),
            podId: pod.id
        )
        let color = plugin.dynamicBarColor(context: PurahPluginContext(
            pod: pod, edge: edge, railWidth: railWidth, slotHeight: barSlotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id), isExpanded: isActive,
            isPinned: isPinned, accentColor: palette.podColor(for: pod.id, store: store),
            palette: palette, store: store, requestExpand: {}, requestDismiss: {}, togglePin: {},
            alertStyle: resolvedAlertStyle
        )) ?? palette.podColor(for: pod.id, store: store)

        let barContext = PurahPluginContext(
            pod: pod,
            edge: edge,
            railWidth: railWidth,
            slotHeight: barSlotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            isExpanded: isActive,
            isPinned: isPinned,
            accentColor: color,
            palette: palette,
            store: store,
            requestExpand: {
                store.activateDrawer(podId: pod.id)
            },
            requestDismiss: {
                withAnimation(PurahMotionPolicy.drawerExit) {
                    if store.activeDrawerItemId == pod.id || store.activeDrawerPodId == pod.id {
                        store.dismissActiveDrawer()
                    } else {
                        if store.hoveredPodId == pod.id {
                            store.hoveredPodId = nil
                        }
                        store.onDismissPreviewPanel?()
                        store.activePreviewScreenFrame = nil
                        store.activeDropdownScreenFrame = nil
                        store.invalidateLayoutCache()
                    }
                }
            },
            togglePin: {
                withAnimation(PurahMotionPolicy.buttonPop) {
                    store.togglePinItem(id: pod.id)
                }
            },
            alertStyle: resolvedAlertStyle
        )

        let drawerContext = PurahPluginContext(
            pod: pod,
            edge: edge,
            railWidth: railWidth,
            slotHeight: drawerSlotH,
            drawerWidth: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            isExpanded: isActive,
            isPinned: isPinned,
            accentColor: color,
            palette: palette,
            store: store,
            requestExpand: barContext.requestExpand,
            requestDismiss: barContext.requestDismiss,
            togglePin: barContext.togglePin,
            alertStyle: resolvedAlertStyle
        )

        let isPodAlerting = isPluginPodAlerting(plugin: plugin, pod: pod, context: barContext)
        let podActivity = plugin.activity(store: store)

        ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
            PurahHostRailBarView(
                descriptor: plugin.railBarDescriptor(context: barContext),
                context: barContext
            )
                .frame(width: railWidth, height: barSlotH)
                .dynamicActivitySweep(
                    isWorking: podActivity == .working,
                    baseWidth: railWidth
                )
                .dynamicAttentionBeacon(
                    isAlerting: isPodAlerting,
                    edge: edge,
                    baseWidth: railWidth,
                    color: color,
                    alertStyle: resolvedAlertStyle,
                    haloLimit: PurahRailCanvas.haloLimit(baseWidth: railWidth)
                )
                .shadow(color: isThisPodActive ? color.opacity(0.6) : .clear, radius: isThisPodActive ? 6 : 0)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(pod.name)
                .accessibilityValue(isThisPodActive ? "Expanded" : "Collapsed")
                .accessibilityHint("Open \(pod.name) drawer")
                .accessibilityAddTraits(isThisPodActive ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction {
                    plugin.onRailBarTap(subItemId: nil, context: barContext)
                }
                .onTapGesture {
                    plugin.onRailBarTap(subItemId: nil, context: barContext)
                }
                .frame(
                    width: store.isRailDragInteractive(on: edge) ? max(railWidth, 28.0) : railWidth,
                    height: barSlotH,
                    alignment: edge == .right ? .trailing : .leading
                )
                .contentShape(Rectangle())
                .modifier(PurahDropIngestionModifier(
                    types: plugin.supportedDropTypes,
                    isTargeted: Binding(
                        get: { isDropTargeted },
                        set: { targeted in
                            withAnimation(PurahMotionPolicy.hover) {
                                isDropTargeted = targeted
                            }
                        }
                    )
                ) { providers in
                    plugin.onDrop(providers: providers, context: drawerContext)
                })

            if !isActive,
               isDropTargeted,
               let badge = PurahHandoffRouter.dragIntentBadge(for: plugin) {
                PurahRailDropIntentBadgeView(badge: badge, accentColor: color, edge: edge)
                    .padding(edge == .left ? .leading : .trailing, railWidth + 8)
                    .frame(height: barSlotH, alignment: .center)
            }

            if isActive {
                pluginDrawerCard(plugin: plugin, pod: pod, context: drawerContext, totalHeight: drawerSlotH)
                    .offset(y: drawerOffsetY)
                    .transition(drawerTransition)
                    .onAppear {
                        acknowledgePluginPodAlerts(plugin: plugin, pod: pod, context: barContext)
                    }
            }
        }
        .frame(
            maxWidth: .infinity,
            minHeight: barSlotH,
            maxHeight: barSlotH,
            alignment: edge == .right ? .topTrailing : .topLeading
        )
    }

    @ViewBuilder
    private func pluginDrawerCard(
        plugin: any PurahPodPlugin,
        pod: SlotPod,
        context: PurahPluginContext,
        totalHeight: CGFloat
    ) -> some View {
        let color = context.accentColor
        let inkColor = color.adaptiveInk(for: colorScheme)
        let isPinned = context.isPinned
        let padV = min(
            CGFloat(PurahSurfaceTokens(colorScheme: colorScheme).geometry.drawerPadding),
            max(6, totalHeight * 0.12)
        )
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: plugin.manifest.systemIcon)
                    .foregroundColor(inkColor)
                    .font(.caption)
                Text(plugin.manifest.displayName)
                    .font(PurahSurfaceTokens(colorScheme: colorScheme).displayFont(size: 11, weight: .bold))
                    .tracking(PurahSurfaceTokens(colorScheme: colorScheme).titleTracking)
                    .foregroundColor(PurahSurfaceTokens(colorScheme: colorScheme).hudPrimaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if let accessory = plugin.makeHeaderAccessoryView(context: context) {
                    accessory
                }

                Spacer(minLength: 4)

                PurahHeaderGroup(showsSurface: true) {
                    if let trailing = plugin.makeHeaderTrailingView(context: context) {
                        trailing
                        PurahHeaderDivider()
                    }

                    PurahHeaderButton(
                        systemImage: "gearshape",
                        help: String(format: "help.openSettingsNamed".localized, plugin.manifest.displayName)
                    ) {
                        store.openPluginSettings(id: pod.id)
                    }

                    pinButton(id: pod.id, isPinned: isPinned, color: color)
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)
            }
            .frame(height: 22)
            .zIndex(1)

            plugin.makeDrawerView(context: context)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
        .padding(.leading, edge == .left ? 12 : 14)
        .padding(.trailing, edge == .left ? 14 : 12)
        .padding(.vertical, padV)
        .frame(
            width: store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id),
            height: totalHeight,
            alignment: edge == .left ? .topLeading : .topTrailing
        )
        .clipped()
        .liquidDrawerBackground(shape: drawerShape, accentColor: color)
        .purahDropIngestion(
            types: (!plugin.handoffTargets.isEmpty && pod.id != "shelf" && pod.id != "ai")
                ? plugin.supportedDropTypes
                : [],
            onDrop: { providers in
                plugin.onDrop(providers: providers, context: context)
            }
        )
        .purahContextMenu(
            PurahContextMenuBuilder.hostEntries(
                pluginActions: plugin.contextMenuActions(subItemId: nil, context: context),
                displayName: plugin.manifest.displayName,
                isPinned: isPinned,
                pinTarget: .drawer,
                onConfigure: { store.openPluginSettings(id: pod.id) },
                onTogglePin: { store.togglePinItem(id: pod.id) },
                onUnmount: { store.togglePodEnabled(id: pod.id) }
            ),
            store: store,
            isFallbackHostMenu: true
        )
    }

    @ViewBuilder
    private func genericRailBar(
        pod: SlotPod,
        totalHeight: CGFloat,
        railWidth: CGFloat,
        isThisPodActive: Bool
    ) -> some View {
        let color = palette.podColor(for: pod.id, store: store)
        RoundedRectangle(cornerRadius: 3.5)
            .fill(color.opacity(0.5))
            .frame(width: railWidth, height: totalHeight)
            .shadow(color: isThisPodActive ? color.opacity(0.6) : .clear, radius: isThisPodActive ? 6 : 0)
    }

    private func pinButton(id: String, isPinned: Bool, color: Color) -> some View {
        PurahPinButton(isPinned: isPinned, tintColor: color, showsDisc: false) {
            store.togglePinItem(id: id)
        }
    }
}

public enum RailPagePortalDirection: Sendable {
    case previous
    case next
}

public struct RailPagePortalView: View {
    public let edge: MountEdge
    public let direction: RailPagePortalDirection
    public let currentPage: Int
    public let pageCount: Int
    public let barWidth: CGFloat
    public let accentColor: Color
    public var isRevealed: Bool = false
    public var isAlerting: Bool = false
    public var alertingPageIndices: Set<Int> = []
    public var alertColor: Color? = nil
    public var alertStyle: PluginAlertStyle = .breathingBeacon
    public let onTrigger: () -> Void

    @State private var isHovered: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        edge: MountEdge,
        direction: RailPagePortalDirection,
        currentPage: Int,
        pageCount: Int,
        barWidth: CGFloat = 8.0,
        accentColor: Color,
        isRevealed: Bool = false,
        isAlerting: Bool = false,
        alertingPageIndices: Set<Int> = [],
        alertColor: Color? = nil,
        alertStyle: PluginAlertStyle = .breathingBeacon,
        onTrigger: @escaping () -> Void
    ) {
        self.edge = edge
        self.direction = direction
        self.currentPage = currentPage
        self.pageCount = pageCount
        self.barWidth = barWidth
        self.accentColor = accentColor
        self.isRevealed = isRevealed
        self.isAlerting = isAlerting
        self.alertingPageIndices = alertingPageIndices
        self.alertColor = alertColor
        self.alertStyle = alertStyle
        self.onTrigger = onTrigger
    }

    private var portalWidth: CGFloat {
        max(barWidth + 6.0, 14.0)
    }

    private var portalShape: UnevenRoundedRectangle {
        if edge == .right {
            return UnevenRoundedRectangle(
                topLeadingRadius: 7,
                bottomLeadingRadius: 7,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
        } else {
            return UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 7,
                topTrailingRadius: 7,
                style: .continuous
            )
        }
    }

    public var body: some View {
        let visible = isRevealed || isHovered || isAlerting
        let effectiveColor = isAlerting ? (alertColor ?? accentColor) : accentColor
        Button {
            onTrigger()
        } label: {
            VStack(spacing: 1.5) {
                if direction == .previous {
                    Image(systemName: "chevron.compact.up")
                        .font(.system(size: 6.5, weight: .black))
                        .foregroundColor(isHovered ? tokens.hudPrimaryInk : effectiveColor)
                }

                VStack(spacing: 1.5) {
                    ForEach(0..<min(pageCount, 4), id: \.self) { idx in
                        let isPageAlerting = alertingPageIndices.contains(idx)
                        let dotColor = isPageAlerting
                            ? (alertColor ?? .orange)
                            : (idx == currentPage ? effectiveColor : effectiveColor.opacity(0.28))
                        let dotSize: CGFloat = isPageAlerting ? 3.5 : 2.5
                        Circle()
                            .fill(dotColor)
                            .frame(width: dotSize, height: dotSize)
                            .shadow(
                                color: (isPageAlerting || idx == currentPage) ? dotColor.opacity(0.85) : .clear,
                                radius: isPageAlerting ? 3.5 : 2.0
                            )
                    }
                }

                if direction == .next {
                    Image(systemName: "chevron.compact.down")
                        .font(.system(size: 6.5, weight: .black))
                        .foregroundColor(isHovered ? tokens.hudPrimaryInk : effectiveColor)
                }
            }
            .frame(width: portalWidth, height: 20.0)
            .background(
                portalShape
                    .fill(tokens.controlElevatedFill)
                    .overlay(
                        portalShape
                            .fill(effectiveColor.opacity(isHovered ? 0.28 : (isAlerting ? 0.22 : 0.12)))
                    )
                    .overlay(
                        portalShape
                            .strokeBorder(effectiveColor.opacity(isHovered ? 0.9 : (isAlerting ? 0.85 : 0.45)), lineWidth: (isHovered || isAlerting) ? 1.2 : 0.8)
                    )
            )
            .dynamicAttentionBeacon(
                isAlerting: isAlerting,
                edge: edge,
                baseWidth: portalWidth,
                color: effectiveColor,
                alertStyle: alertStyle,
                haloLimit: PurahRailCanvas.haloLimit(baseWidth: portalWidth)
            )
            .shadow(color: effectiveColor.opacity(isHovered ? 0.75 : (isAlerting ? 0.65 : 0.25)), radius: (isHovered || isAlerting) ? 6 : 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("help.switchRailPage".localized)
        .opacity(visible ? 1.0 : 0.0)
        .offset(x: visible ? 0 : (edge == .left ? -16 : 16))
        .animation(PurahMotionPolicy.animation(PurahMotionPolicy.micro, reduceMotion: reduceMotion), value: visible)
        .onPurahHover { hovering in
            withAnimation(PurahMotionPolicy.fastSpring(reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
    }
}

@MainActor
private final class AmbientRailStripWindowReference {
    weak var window: NSWindow?
}

private final class AmbientRailWindowTrackingView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil || newWindow != window {
            removeWindowObservers()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowChanges()
        onWindowChange?(window)
    }

    /// `viewDidMoveToWindow` only fires on entry/exit. A menu stays open while
    /// the same rail window is repositioned, so its screen-relative frame must
    /// be recomputed when that window moves or lands on another display.
    private func observeWindowChanges() {
        removeWindowObservers()
        guard let window else { return }
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(windowFrameOrScreenDidChange(_:)),
            name: NSWindow.didMoveNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowFrameOrScreenDidChange(_:)),
            name: NSWindow.didChangeScreenNotification,
            object: window
        )
    }

    private func removeWindowObservers() {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func windowFrameOrScreenDidChange(_ notification: Notification) {
        onWindowChange?(notification.object as? NSWindow ?? window)
    }
}

private struct AmbientRailWindowReader: NSViewRepresentable {
    let onChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> AmbientRailWindowTrackingView {
        let view = AmbientRailWindowTrackingView()
        view.onWindowChange = onChange
        return view
    }

    func updateNSView(_ nsView: AmbientRailWindowTrackingView, context: Context) {
        nsView.onWindowChange = onChange
    }
}

/// Owns the page-portal buttons for `AmbientRailStripView`.
///
/// The off-page alert colour resolves through `palette.podColor(for:store:)`,
/// which asks every plugin for its live accent (`HardwareVitalsPlugin` reads
/// telemetry once a second). Keeping that read in a dedicated child view means
/// the 1Hz vitals tick invalidates only the portals, never the rail body.
private struct RailPagePortalOverlay: View {
    let edge: MountEdge
    let store: PurahWorkspaceStore
    let palette: ThemePalette
    let currentPage: Int
    let pageCount: Int
    let barWidth: CGFloat
    let totalHeight: CGFloat

    var body: some View {
        let alertingPages = store.alertingPageIndices(for: edge, totalHeight: Double(totalHeight))
        let offPageAlert = store.firstOffPageAlertingPod(for: edge, totalHeight: Double(totalHeight))
        let offPageAlertColor = offPageAlert.map { palette.podColor(for: $0.pod.id, store: store) }
        let offPageAlertStyle: PluginAlertStyle = {
            guard let offPageAlert,
                  let plugin = PluginRegistry.shared.plugin(for: offPageAlert.pod.id) else {
                return .subtleGlow
            }
            return store.resolvedAlertStyle(
                declared: plugin.alertStyle(store: store),
                podId: offPageAlert.pod.id
            )
        }()
        let isTopPortalAlerting = offPageAlertStyle != .off
            && (offPageAlert.map { $0.pageIndex < currentPage } ?? false)
        let isBottomPortalAlerting = offPageAlertStyle != .off
            && (offPageAlert.map { $0.pageIndex > currentPage } ?? false)

        RailPagePortalView(
            edge: edge,
            direction: .previous,
            currentPage: currentPage,
            pageCount: pageCount,
            barWidth: barWidth,
            accentColor: palette.primaryAccent,
            isRevealed: store.isPagePortalRevealed(for: edge, isTop: true) || isTopPortalAlerting,
            isAlerting: isTopPortalAlerting,
            alertingPageIndices: alertingPages,
            alertColor: offPageAlertColor,
            alertStyle: offPageAlertStyle
        ) {
            store.dismissActiveDrawer()
            withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.pageFlip)) {
                store.cycleRailPage(for: edge, delta: -1)
                store.triggerControlHaptic(.alignment)
            }
        }
        .offset(y: 22.0)
        .zIndex(200)

        RailPagePortalView(
            edge: edge,
            direction: .next,
            currentPage: currentPage,
            pageCount: pageCount,
            barWidth: barWidth,
            accentColor: palette.primaryAccent,
            isRevealed: store.isPagePortalRevealed(for: edge, isTop: false) || isBottomPortalAlerting,
            isAlerting: isBottomPortalAlerting,
            alertingPageIndices: alertingPages,
            alertColor: offPageAlertColor,
            alertStyle: offPageAlertStyle
        ) {
            store.dismissActiveDrawer()
            withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.pageFlip)) {
                store.cycleRailPage(for: edge, delta: 1)
                store.triggerControlHaptic(.alignment)
            }
        }
        .offset(y: max(totalHeight - 42.0, 52.0))
        .zIndex(200)
    }
}
