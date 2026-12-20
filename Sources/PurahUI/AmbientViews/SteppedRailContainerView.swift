// Sources/PurahUI/AmbientViews/SteppedRailContainerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct SteppedRailContainerView: View {
    public let plugin: any PurahPodPlugin
    public let pod: SlotPod
    public let context: PurahPluginContext
    public let totalHeight: CGFloat
    public let edge: MountEdge
    public let store: PurahWorkspaceStore
    public let startY: CGFloat
    public let screenHeight: CGFloat
    @State private var isDropTargeted: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(
        plugin: any PurahPodPlugin,
        pod: SlotPod,
        context: PurahPluginContext,
        totalHeight: CGFloat,
        edge: MountEdge? = nil,
        store: PurahWorkspaceStore? = nil,
        startY: CGFloat = 0.0,
        screenHeight: CGFloat = 900.0
    ) {
        self.plugin = plugin
        self.pod = pod
        self.context = context
        self.totalHeight = totalHeight
        self.edge = edge ?? context.edge
        self.store = store ?? context.store
        self.startY = startY
        self.screenHeight = screenHeight
    }

    public var body: some View {
        let policy = plugin.decomposedPolicy(store: store)
        let allItems = plugin.steppedItems(context: context)
        let minChipH: CGFloat = policy.minChipHeight
        let spacing: CGFloat = policy.spacing
        let isDynamicAccordion = store.isBreathingActive(for: edge)
        let barW = max(context.railWidth, CGFloat(store.railBarWidth))

        let slice = RailSpatialEngine.resolveSteppedSlice(
            allItems: allItems,
            podId: pod.id,
            policy: policy,
            spanHeight: totalHeight,
            isDynamicAccordion: isDynamicAccordion,
            activeDrawerItemId: store.activeDrawerItemId,
            isItemPinned: { store.isItemPinned(id: $0) }
        )
        let displayItems = slice.displayItems
        let railChipIDs = slice.railChipIDs
        let slotH = slice.slotHeight
        let displaySpanH = slice.displaySpanHeight

        Group {
            if displayItems.isEmpty {
                PurahHostRailBarView(
                    descriptor: plugin.railBarDescriptor(context: context),
                    context: context
                )
                    .frame(width: barW, height: totalHeight)
                    .frame(
                        width: store.isRailDragInteractive(on: edge) ? max(barW, 28.0) : barW,
                        height: totalHeight,
                        alignment: edge == .right ? .trailing : .leading
                    )
                    .contentShape(Rectangle())
            } else {
                VStack(alignment: edge == .left ? .leading : .trailing, spacing: spacing) {
                    ForEach(Array(displayItems.enumerated()), id: \.element.id) { idx, subItem in
                        let isPinned = store.isItemPinned(id: subItem.id)
                        let isActive = (subItem.id == store.activeDrawerItemId || isPinned)
                        let state: ItemDrawerState = isActive ? .expandedDrawer : .dockedFlush
                        // The chip is drawn from a clear shape with no text, so
                        // VoiceOver had nothing to read and nothing to activate.
                        let activate: () -> Void = {
                            let subContext = makeSubItemContext(for: subItem, itemH: slotH, isActive: state == .expandedDrawer, isPinned: isPinned, visibleIDs: railChipIDs)
                            plugin.onRailBarTap(subItemId: subItem.id, context: subContext)
                        }

                        // Coordinate alignment: an expanded card is chip height
                        // plus the host header, and is kept on screen at both
                        // edges. Same numbers as the hit box in the store.
                        let cardH = PurahSteppedCardMetrics.cardHeight(slotHeight: slotH, minChipHeight: minChipH)
                        let effectiveChipH = isActive ? cardH : slotH
                        let itemTop = startY + CGFloat(idx) * (slotH + spacing)
                        let shift = isActive
                            ? PurahSteppedCardMetrics.verticalShift(itemTop: itemTop, cardHeight: cardH, screenHeight: screenHeight)
                            : 0.0

                        ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
                            subItemChip(subItem: subItem, state: state, isPinned: isPinned, itemH: effectiveChipH, visibleIDs: railChipIDs)
                                .id(subItem.id)
                                .offset(y: -shift)
                                // Zero Ghosting: chips are physical bezel
                                // extensions, so a smart-folded chip tucks
                                // back into the edge rather than fading out.
                                .transition(.asymmetric(
                                    insertion: .move(edge: edge == .right ? Edge.trailing : Edge.leading),
                                    removal: .move(edge: edge == .right ? Edge.trailing : Edge.leading)
                                ))

                            // Scope rail tap gestures strictly to the rail bar indicator shape (not the entire ZStack containing expanded card)
                            RoundedRectangle(cornerRadius: min(barW / 2, 4))
                                .fill(Color.clear)
                                .frame(width: barW, height: slotH)
                                .contentShape(Rectangle())
                                .onTapGesture(perform: activate)
                                // A slot is a button.
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(subItem.title))
                                .accessibilityValue(isActive ? "Expanded" : "Collapsed")
                                .accessibilityHint("Open \(subItem.title)")
                                .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { activate() }
                        }
                        .frame(maxWidth: .infinity, minHeight: slotH, maxHeight: slotH, alignment: edge == .right ? .topTrailing : .topLeading)
                        .zIndex(isActive ? 100 : Double(10 - idx))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: displaySpanH, maxHeight: displaySpanH, alignment: edge == .left ? .topLeading : .topTrailing)
            }
        }
        .animation(PurahMotionPolicy.animation(PurahMotionPolicy.railReflow, reduceMotion: reduceMotion), value: totalHeight)
        .animation(PurahMotionPolicy.animation(PurahMotionPolicy.railReflow, reduceMotion: reduceMotion), value: store.activeDrawerItemId)
        .overlay(alignment: edge == .left ? .leading : .trailing) {
            if isDropTargeted,
               store.activeDrawerItemId == nil || !plugin.ownsSubItemId(store.activeDrawerItemId ?? "", store: store),
               let badge = PurahHandoffRouter.dragIntentBadge(for: plugin) {
                PurahRailDropIntentBadgeView(badge: badge, accentColor: context.accentColor, edge: edge)
                    .padding(edge == .left ? .leading : .trailing, barW + 8)
            }
        }
        .modifier(PurahDropIngestionModifier(
            types: plugin.supportedDropTypes,
            isTargeted: Binding(
                get: { isDropTargeted },
                set: { targeted in
                    withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion)) {
                        isDropTargeted = targeted
                    }
                }
            )
        ) { providers in
            plugin.onDrop(providers: providers, context: context)
        })
    }

    private func makeSubItemContext(for subItem: PurahPluginSubItem, itemH: CGFloat, isActive: Bool, isPinned: Bool, visibleIDs: Set<String> = []) -> PurahPluginContext {
        PurahPluginContext(
            pod: pod,
            edge: edge,
            railWidth: CGFloat(store.railBarWidth),
            slotHeight: itemH,
            drawerWidth: steppedCardWidth(for: subItem),
            isExpanded: isActive,
            isPinned: isPinned,
            accentColor: subItem.tintColorHex.flatMap { Color(hex: $0) } ?? context.accentColor,
            palette: palette,
            storage: context.storage,
            store: store,
            visibleSubItemIds: visibleIDs,
            requestExpand: {
                store.activateDrawer(podId: pod.id, itemId: subItem.id)
            },
            requestDismiss: {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.drawerExit, reduceMotion: reduceMotion)) {
                    if store.activeDrawerItemId == subItem.id || store.activeDrawerPodId == pod.id {
                        store.dismissActiveDrawer()
                    }
                }
            },
            togglePin: {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.pin, reduceMotion: reduceMotion)) {
                    store.togglePinItem(id: subItem.id)
                }
            },
            alertStyle: context.alertStyle,
            showToast: context.showToast,
            showWarning: context.showWarning,
            performHaptic: context.performHaptic,
            isSoundEnabled: context.isSoundEnabled,
            isHapticsEnabled: context.isHapticsEnabled,
            isDrawerPopHapticEnabled: context.isDrawerPopHapticEnabled,
            isControlHapticEnabled: context.isControlHapticEnabled,
            notificationSound: context.notificationSound,
            playSound: context.playSound
        )
    }

    /// A stepped chip may declare a narrower card than the composite drawer.
    /// The drawn card and its click-through frame must come from the same
    /// number, or the extra width is either unclickable or claims desktop it
    /// does not cover.
    private func steppedCardWidth(for subItem: PurahPluginSubItem) -> CGFloat {
        if let declared = store.capabilityProvider(for: pod.id)?.steppedDrawerWidth(store: store) {
            return declared
        }
        return store.effectiveDrawerWidth(for: subItem.title, baseWidth: 280.0, podId: pod.id)
    }

    @ViewBuilder
    private func subItemChip(
        subItem: PurahPluginSubItem,
        state: ItemDrawerState,
        isPinned: Bool,
        itemH: CGFloat,
        visibleIDs: Set<String>
    ) -> some View {
        let subContext = makeSubItemContext(for: subItem, itemH: itemH, isActive: state == .expandedDrawer, isPinned: isPinned, visibleIDs: visibleIDs)
        if state == .expandedDrawer, PurahPluginSubItem.isMoreItemsID(subItem.id),
           let content = plugin.makeOverviewDrawerContent(context: subContext) {
            // Zero Ghosting: the overview is a drawer-grade solid card, so it
            // must slide back into the bezel at full opacity — an opacity fade
            // makes it read as a translucent ghost floating over user content.
            overviewShell(subItem: subItem, context: subContext, content: content, height: itemH)
                .transition(.asymmetric(
                    insertion: .move(edge: edge == .right ? Edge.trailing : Edge.leading),
                    removal: .move(edge: edge == .right ? Edge.trailing : Edge.leading)
                ))
        } else if let hosted = hostedSteppedChip(
            subItem: subItem,
            state: state,
            isPinned: isPinned,
            itemH: itemH,
            visibleIDs: visibleIDs
        ) {
            hosted
        } else if let customDrawer = plugin.makeSteppedDrawerView(subItemId: subItem.id, context: subContext) {
            let tintColor: Color = subItem.tintColorHex.flatMap { Color(hex: $0) } ?? context.accentColor
            ZStack(alignment: edge == .right ? .trailing : .leading) {
                subItemIndicatorBar(subItem: subItem, itemH: itemH, tintColor: tintColor)
                    .transaction { t in
                        if !store.isBreathingActive(for: edge) {
                            t.animation = nil
                        }
                    }

                customDrawer
            }
            .frame(maxWidth: .infinity, minHeight: itemH, maxHeight: itemH, alignment: edge == .right ? .trailing : .leading)
        } else {
            genericSubItemChip(
                subItem: subItem,
                state: state,
                isPinned: isPinned,
                itemH: itemH
            )
        }
    }

    // MARK: - Host-owned stepped card

    /// A plugin that returns body content or row accessory gets the standard card:
    /// rail bar, background, header with settings/pin, on-screen clamp, entrance/exit
    /// motion. It keeps the plugin out of height and chrome maths.
    private func hostedSteppedChip(
        subItem: PurahPluginSubItem,
        state: ItemDrawerState,
        isPinned: Bool,
        itemH: CGFloat,
        visibleIDs: Set<String>
    ) -> AnyView? {
        let isExpanded = (state == .expandedDrawer)
        let minChipH = plugin.decomposedPolicy(store: store).minChipHeight
        let cardH = PurahSteppedCardMetrics.cardHeight(slotHeight: itemH, minChipHeight: minChipH)
        let bodyH = PurahSteppedCardMetrics.bodyHeight(cardHeight: cardH)
        let contentContext = makeSubItemContext(
            for: subItem,
            itemH: bodyH,
            isActive: isExpanded,
            isPinned: isPinned,
            visibleIDs: visibleIDs
        )
        // Row accessories size themselves against the card, not the body.
        let rowContext = makeSubItemContext(
            for: subItem,
            itemH: cardH,
            isActive: isExpanded,
            isPinned: isPinned,
            visibleIDs: visibleIDs
        )
        let content = plugin.makeSteppedDrawerContent(subItemId: subItem.id, context: contentContext)
        let accessory = plugin.makeSteppedRowAccessory(subItemId: subItem.id, context: rowContext)
        guard content != nil || accessory != nil else {
            return nil
        }
        // A minimum-size chip is its row and nothing else. The plugin declares
        // the body height it can actually render at, so a graph is not squeezed
        // into a sliver under the row.
        let minBodyH = max(8.0, plugin.steppedDrawerMinimumBodyHeight(subItemId: subItem.id))
        let showsBody = bodyH >= minBodyH

        let tintColor: Color = subItem.tintColorHex.flatMap { Color(hex: $0) } ?? context.accentColor
        return AnyView(
            ZStack(alignment: edge == .right ? .trailing : .leading) {
                subItemIndicatorBar(subItem: subItem, itemH: itemH, tintColor: tintColor)
                    .transaction { t in
                        if !store.isBreathingActive(for: edge) {
                            t.animation = nil
                        }
                    }

                if isExpanded {
                    hostedSteppedCard(
                        subItem: subItem,
                        isPinned: isPinned,
                        cardH: cardH,
                        tintColor: tintColor,
                        accessory: accessory,
                        content: showsBody ? content : nil
                    )
                    .transition(.move(edge: edge == .right ? .trailing : .leading))
                }
            }
            .frame(maxWidth: .infinity, minHeight: itemH, maxHeight: itemH, alignment: edge == .right ? .trailing : .leading)
            .animation(
                PurahMotionPolicy.animation(
                    isExpanded ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit,
                    reduceMotion: reduceMotion
                ),
                value: isExpanded
            )
        )
    }

    private func hostedSteppedCard(
        subItem: PurahPluginSubItem,
        isPinned: Bool,
        cardH: CGFloat,
        tintColor: Color,
        accessory: AnyView?,
        content: AnyView?
    ) -> some View {
        let effectiveW = steppedCardWidth(for: subItem)
        let rowH = PurahSteppedCardMetrics.rowHeight(cardHeight: cardH)
        let hasBody = content != nil
        let showsRowFill = subItem.showsRowFill
            && subItem.gaugeStyle == .solid
            && (subItem.gaugeRatio ?? 0) > 0
        let subCtx = makeSubItemContext(
            for: subItem,
            itemH: cardH,
            isActive: true,
            isPinned: isPinned
        )

        return VStack(alignment: .leading, spacing: PurahSteppedCardMetrics.rowGap) {
            HStack(alignment: .center, spacing: 8) {
                steppedRow(
                    subItem: subItem,
                    scale: PurahSteppedCardMetrics.rowScale(cardHeight: cardH),
                    rowH: rowH,
                    tintColor: tintColor
                )

                // The row hugs its content so an accessory (a battery chart)
                // can take the width the text does not need.
                Spacer(minLength: 8)

                // The trailing column belongs to the host: a plugin action sits
                // to its left, never inside it, so it cannot collide with gear/pin.
                if let accessory {
                    accessory
                }

                PurahDrawerHeaderTools(
                    onSettings: { store.openPluginSettings(id: pod.id) },
                    settingsHelp: String(format: "help.openSettingsNamed".localized, plugin.manifest.displayName),
                    isPinned: isPinned,
                    tintColor: tintColor,
                    onTogglePin: {
                        withAnimation(PurahMotionPolicy.pin) {
                            store.togglePinItem(id: subItem.id)
                        }
                    }
                )
            }
            .frame(height: rowH)
            .zIndex(1)

            if let content {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.bottom, 6)
                    .clipped()
            }
        }
        // A row-fill chip reads its row as a band of the pod's card: at the
        // card's top edge when a body follows it, centred when the row is the
        // whole card. Other chips keep the block-centred card they always had.
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: subItem.showsRowFill ? (hasBody ? .topLeading : .leading) : .leading
        )
        .padding(.leading, edge == .left ? 12 : 18)
        .padding(.trailing, edge == .left ? 18 : 12)
        .padding(.vertical, PurahSteppedCardMetrics.verticalPadding)
        .frame(width: effectiveW, height: cardH, alignment: edge == .left ? .leading : .trailing)
        .clipped()
        .background {
            if showsRowFill, let ratio = subItem.gaugeRatio {
                GeometryReader { geo in
                    let fillWidth = max(geo.size.width * CGFloat(min(max(ratio, 0), 1)), 0)
                    PurahDrawerShape.edgeFlush(edge: edge, radius: 2)
                    .fill(tintColor.opacity(subItem.state == .alerting ? 0.22 : 0.12))
                    .frame(
                        width: fillWidth,
                        // A row with no body behind it *is* the card, so the
                        // ratio band runs edge to edge instead of leaving a
                        // dead strip below the row.
                        height: hasBody
                            ? rowH + PurahSteppedCardMetrics.verticalPadding * 2
                            : cardH
                    )
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: edge == .right ? .topTrailing : .topLeading
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .liquidDrawerBackground(shape: drawerShape, accentColor: tintColor)
        .purahContextMenu(
            PurahContextMenuBuilder.hostEntries(
                pluginActions: plugin.contextMenuActions(subItemId: subItem.id, context: subCtx),
                displayName: plugin.manifest.displayName,
                isPinned: isPinned,
                pinTarget: .item,
                onConfigure: { store.openPluginSettings(id: pod.id) },
                onTogglePin: {
                    withAnimation(PurahMotionPolicy.pin) {
                        store.togglePinItem(id: subItem.id)
                    }
                }
            ),
            store: store,
            isFallbackHostMenu: true
        )
    }

    /// The chip's single row. A chip has no header — this row *is* the card, and
    /// every dimension in it scales with the card so a 40pt chip and a 120pt
    /// chip read as the same row rather than a small one with a dead band.
    @ViewBuilder
    private func steppedRow(
        subItem: PurahPluginSubItem,
        scale: CGFloat,
        rowH: CGFloat,
        tintColor: Color
    ) -> some View {
        if subItem.showsRowFill, subItem.gaugeStyle == .solid, subItem.gaugeRatio != nil {
            gaugeRow(subItem: subItem, scale: scale, rowH: rowH, tintColor: tintColor)
        } else {
            standardSteppedRow(
                subItem: subItem,
                scale: scale,
                rowH: rowH,
                tintColor: tintColor
            )
        }
    }

    /// A gauge chip's row is a row of the pod's own card: a dot, the metric's
    /// name, its live value, and nothing else. The ratio is not drawn here —
    /// it is the row's background, laid down by `hostedSteppedCard`, so a 30%
    /// and a 90% row differ by the width of that band and not by a second
    /// hairline gauge competing with the type.
    private func gaugeRow(
        subItem: PurahPluginSubItem,
        scale: CGFloat,
        rowH: CGFloat,
        tintColor: Color
    ) -> some View {
        let inkColor = tintColor.adaptiveInk(for: colorScheme)
        return HStack(alignment: .center, spacing: 6 * scale) {
            Circle()
                .fill(inkColor)
                .frame(width: 6 * scale, height: 6 * scale)

            VStack(alignment: .leading, spacing: 1) {
                // The five metric names are short by design; the name keeps
                // its width and the value gives way, never the other way
                // round (a "DI…" chip says nothing).
                Text(subItem.title)
                    .font(.system(size: 10.5 * scale, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if let subtitle = subItem.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 8.5 * scale, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .layoutPriority(2)

            Spacer(minLength: 6 * scale)

            if let value = subItem.gaugeValue {
                Text(value)
                    .font(.system(size: 14 * scale, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(inkColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
        }
        .frame(height: rowH)
        .layoutPriority(1)
    }

    private func standardSteppedRow(
        subItem: PurahPluginSubItem,
        scale: CGFloat,
        rowH: CGFloat,
        tintColor: Color
    ) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let inkColor = tintColor.adaptiveInk(for: colorScheme)
        let isDark = colorScheme == .dark
        let iconSize = min(26.0 * scale, rowH)
        let titleSize = 13 * scale
        let subtitleSize = 11 * scale
        let badgeSize = 8.5 * scale

        return HStack(spacing: 6 * scale) {
            RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                .fill(inkColor.opacity(isDark ? 0.18 : 0.12))
                .frame(width: iconSize, height: iconSize)
                .overlay(
                    Image(systemName: subItem.systemIcon)
                        .font(.system(size: 14 * scale, weight: .semibold))
                        .foregroundColor(inkColor)
                )

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4 * scale) {
                    Text(subItem.title)
                        .font(tokens.displayFont(size: titleSize, weight: .semibold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(1.0 / max(scale, 1.0))
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if let badge = subItem.badge {
                        Text(badge)
                            .font(.system(
                                size: badgeSize,
                                weight: .heavy,
                                design: tokens.fontDesign
                            ))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4 * scale)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(inkColor.opacity(isDark ? 0.20 : 0.12)))
                            .foregroundColor(inkColor)
                    }
                }

                // The live second line: a calendar's time and place, a note's
                // path. It rides here because the shortest chip has no body.
                if let subtitle = subItem.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(tokens.monoFont(size: subtitleSize, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(1)
        }
        .frame(height: rowH)
        .layoutPriority(1)
    }

    /// Shared "+N" overview shell: rail bar across the merged slot plus the
    /// drawer-grade solid card. Plugins contribute content only; every
    /// overview therefore looks and animates identically.
    private func overviewShell(
        subItem: PurahPluginSubItem,
        context subContext: PurahPluginContext,
        content: AnyView,
        height: CGFloat
    ) -> some View {
        let barW = max(context.railWidth, CGFloat(store.railBarWidth))
        let drawerW = store.effectiveDrawerWidth(baseWidth: pod.drawerWidth, podId: pod.id)
        let tintColor = subContext.accentColor
        let isPinned = store.isItemPinned(id: subItem.id)
        // Fixed compact row: the overview exists to show as many entries as
        // possible, so extra height belongs to the list, never to the header.
        let rowH = PurahSteppedCardMetrics.baseRowHeight

        let barRadius = min(barW / 2, 4)
        let surfaceTokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let padV = min(CGFloat(surfaceTokens.geometry.drawerPadding), max(6, height * 0.12))

        return ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
            RoundedRectangle(cornerRadius: barRadius)
                .fill(tintColor.opacity(0.85))
                .overlay(
                    PurahRailFinishOverlay(
                        tokens: surfaceTokens,
                        barWidth: barW,
                        cornerRadius: barRadius,
                        tintColor: tintColor,
                        edge: edge
                    )
                )
                .frame(width: barW, height: height)

            // The +N card gets the same host row as every chip: icon, title,
            // badge and the gear/pin column. Plugins supply the list only.
            VStack(alignment: .leading, spacing: PurahSteppedCardMetrics.rowGap) {
                HStack(alignment: .center, spacing: 8) {
                    steppedRow(subItem: subItem, scale: 1.0, rowH: rowH, tintColor: tintColor)
                    Spacer(minLength: 8)
                    PurahDrawerHeaderTools(
                        onSettings: { store.openPluginSettings(id: pod.id) },
                        settingsHelp: String(format: "help.openSettingsNamed".localized, plugin.manifest.displayName),
                        isPinned: isPinned,
                        tintColor: tintColor,
                        onTogglePin: {
                            withAnimation(PurahMotionPolicy.pin) {
                                store.togglePinItem(id: subItem.id)
                            }
                        }
                    )
                }
                .frame(height: rowH)
                .zIndex(1)

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
            }
            .padding(.leading, edge == .left ? 12.0 : 18.0)
            .padding(.trailing, edge == .left ? 18.0 : 12.0)
            .padding(.vertical, padV)
            .frame(width: drawerW, height: height, alignment: .topLeading)
            .clipped()
            .liquidDrawerBackground(
                shape: PurahDrawerShape.composite(
                    edge: edge,
                    radius: CGFloat(surfaceTokens.geometry.drawerOuterRadius)
                ),
                accentColor: tintColor
            )
            .purahContextMenu(
                PurahContextMenuBuilder.hostEntries(
                    pluginActions: plugin.contextMenuActions(subItemId: subItem.id, context: subContext),
                    displayName: plugin.manifest.displayName,
                    isPinned: isPinned,
                    pinTarget: .item,
                    onConfigure: { store.openPluginSettings(id: pod.id) },
                    onTogglePin: {
                        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.pin, reduceMotion: reduceMotion)) {
                            store.togglePinItem(id: subItem.id)
                        }
                    }
                ),
                store: store,
                isFallbackHostMenu: true
            )
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: edge == .right ? .topTrailing : .topLeading)
    }

    @ViewBuilder
    private func genericSubItemChip(
        subItem: PurahPluginSubItem,
        state: ItemDrawerState,
        isPinned: Bool,
        itemH: CGFloat
    ) -> some View {
        let tintColor: Color = subItem.tintColorHex.flatMap { Color(hex: $0) } ?? context.accentColor
        let isExpanded = (state == .expandedDrawer)
        let minChipH = plugin.decomposedPolicy(store: store).minChipHeight
        let cardH = isExpanded ? max(itemH, minChipH) : max(itemH, 6.0)

        ZStack(alignment: edge == .right ? .trailing : .leading) {
            subItemIndicatorBar(subItem: subItem, itemH: cardH, tintColor: tintColor)
                .transaction { t in
                    if !store.isBreathingActive(for: edge) {
                        t.animation = nil
                    }
                }

            if isExpanded {
                genericSubItemDrawerCard(subItem: subItem, isPinned: isPinned, cardH: cardH, tintColor: tintColor)
                    .transition(.move(edge: edge == .right ? .trailing : .leading))
            }
        }
        .frame(maxWidth: .infinity, minHeight: cardH, maxHeight: cardH, alignment: edge == .right ? .trailing : .leading)
        .animation(
            PurahMotionPolicy.animation(
                isExpanded ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit,
                reduceMotion: reduceMotion
            ),
            value: isExpanded
        )
    }

    @ViewBuilder
    private func subItemIndicatorBar(subItem: PurahPluginSubItem, itemH: CGFloat, tintColor: Color) -> some View {
        let barW = CGFloat(store.railBarWidth)
        let isGauge = subItem.gaugeStyle == .solid
        let fill = isGauge ? subItem.gaugeRatio : nil
        // A gauge needs a visible empty half: with the track painted in the
        // same tint as the fill, 30% and 90% looked identical. An alerting chip
        // keeps a full-tint track so the whole bar still reads as alarmed.
        let trackColor = isGauge && subItem.state != .alerting
            ? tintColor.opacity(0.20)
            : baseFillColor(for: subItem.state, tintColor: tintColor)
        let alertGlowEnabled = subItem.state == .alerting
            && store.isAlertChannelEnabled(.railEffect, forPodId: pod.id)
            && store.resolvedAlertStyle(declared: plugin.alertStyle(store: store), podId: pod.id) != .off

        ZStack(alignment: .bottom) {
            PurahSegmentGaugeBarView(
                segments: fill.map {
                    [PurahGaugeSegment(id: subItem.id, ratio: $0, color: tintColor)]
                } ?? [],
                barWidth: barW,
                height: itemH,
                trackColor: trackColor,
                minimumVisibleFill: isGauge ? 3 : 4
            )
            // The chip's glow follows its activity state, not the metric level,
            // so it stays on the bar rather than on the filled channel.
            .modifier(OptionalGlow(
                color: tintColor,
                enabled: alertGlowEnabled || subItem.state == .ongoing
            ))

            if subItem.state == .running {
                if plugin.usesActivitySweepForRunningChips {
                    PurahActivitySweepView(isAnimated: PurahMotionPolicy.allowsAmbientAnimation(reduceMotion: reduceMotion))
                        .frame(width: barW, height: itemH)
                        .allowsHitTesting(false)
                } else {
                    Circle()
                        .fill(tokens.hudPrimaryInk)
                        .frame(width: min(max(barW - 2, 3), 5), height: min(max(barW - 2, 3), 5))
                        .padding(.bottom, itemH / 2 - 2.5)
                }
            }
        }
        .frame(width: barW, height: itemH)
    }

    private func baseFillColor(for state: RailItemActivityState, tintColor: Color) -> Color {
        switch state {
        case .normal:
            return tintColor.opacity(0.85)
        case .ongoing:
            return tintColor.opacity(0.95)
        case .alerting:
            return tintColor
        case .inactive:
            return tintColor.opacity(0.35)
        case .running:
            return tintColor.opacity(0.9)
        }
    }

    @ViewBuilder
    private func genericSubItemDrawerCard(
        subItem: PurahPluginSubItem,
        isPinned: Bool,
        cardH: CGFloat,
        tintColor: Color
    ) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let effectiveW = store.effectiveDrawerWidth(for: subItem.title, baseWidth: 280.0, podId: pod.id)
        let subCtx = makeSubItemContext(
            for: subItem,
            itemH: cardH,
            isActive: true,
            isPinned: isPinned
        )

        HStack(spacing: 8) {
            Image(systemName: subItem.systemIcon)
                .foregroundColor(tintColor)
                .font(.system(size: 13))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(subItem.title)
                        .font(tokens.displayFont(size: 11, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)

                    if let badge = subItem.badge {
                        Text(badge)
                            .font(.system(size: 8, weight: .heavy, design: tokens.fontDesign))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(tintColor.opacity(0.2)))
                            .foregroundColor(tintColor)
                    }
                }

                if let subtitle = subItem.subtitle {
                    Text(subtitle)
                        .font(palette.fontMono)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            PurahDrawerHeaderTools(
                onSettings: { store.openPluginSettings(id: pod.id) },
                settingsHelp: String(format: "help.openSettingsNamed".localized, plugin.manifest.displayName),
                isPinned: isPinned,
                tintColor: tintColor,
                onTogglePin: {
                    withAnimation(PurahMotionPolicy.pin) {
                        store.togglePinItem(id: subItem.id)
                    }
                }
            )
        }
        .padding(.leading, edge == .left ? 10 : 20)
        .padding(.trailing, edge == .left ? 20 : 10)
        .padding(.vertical, 4)
        .frame(width: effectiveW, height: cardH)
        .liquidDrawerBackground(shape: drawerShape, accentColor: tintColor)
        .purahContextMenu(
            PurahContextMenuBuilder.hostEntries(
                pluginActions: plugin.contextMenuActions(subItemId: subItem.id, context: subCtx),
                displayName: plugin.manifest.displayName,
                isPinned: isPinned,
                pinTarget: .item,
                onConfigure: { store.openPluginSettings(id: pod.id) },
                onTogglePin: {
                    withAnimation(PurahMotionPolicy.pin) {
                        store.togglePinItem(id: subItem.id)
                    }
                }
            ),
            store: store,
            isFallbackHostMenu: true
        )
    }

    private var drawerShape: UnevenRoundedRectangle {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        return PurahDrawerShape.stepped(
            edge: edge,
            radius: CGFloat(tokens.geometry.steppedOuterRadius)
        )
    }
}

