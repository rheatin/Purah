// Sources/PurahUI/Settings/VisualLayoutSimulatorView.swift
import SwiftUI
import UniformTypeIdentifiers
import PurahCore

public struct VisualLayoutSimulatorView: View {
    public let store: PurahWorkspaceStore

    /// The name being typed for a new profile. Held here rather than in the
    /// store because an abandoned draft is not configuration.
    @State private var newProfileName: String = ""
    /// The profile whose name is being edited, if any.
    @State private var renamingProfileId: UUID?
    @Environment(\.colorScheme) private var colorScheme
    private var theme: ThemeManager {
        ThemeManager.shared
    }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(store: PurahWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let palette = theme.palette

        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 20) {
                // Top Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: "slider.horizontal.2.square")
                                .foregroundColor(palette.primaryAccent)
                                .font(.title2)
                            Text("simulator.title".localized)
                                .font(.title3.weight(.bold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                        }
                        Text("simulator.subtitle".localized)
                            .font(.subheadline)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        store.triggerControlHaptic(.levelChange)
                        store.setLiveRailEditingMode(true)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "viewfinder.rectangular")
                            Text("sculptor.enterButton".localized)
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(palette.primaryAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(palette.primaryAccent.opacity(0.14))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(palette.primaryAccent.opacity(0.65), lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.tactile)

                    Button {
                        withAnimation(PurahMotionPolicy.surface) {
                            store.autoLayoutAll()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text("simulator.magicButton".localized)
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.primaryAccent)
                        .cornerRadius(8)
                        .modifier(OptionalGlow(color: palette.primaryAccent, enabled: palette.useGlow))
                    }
                    .buttonStyle(.tactile)
                }
                .padding(.horizontal, 4)

                // 1. Context Profiles (whole-layout presets)
                contextProfilesCard

                // The miniature screen simulator that used to sit here is gone.
                // Editing belongs to the live rail sculptor (⌃⌥E), which is
                // 1:1 with the real bezel; a scaled-down copy underneath could
                // only approximate the same drags while adding a second set of
                // mount / transfer / page controls that this tab already owns.

                // 2. High-Density Rail Overflow Mode Card
                overflowStrategyCard

                // 3. Rail Module Assembly Card
                moduleAssemblyCard

                // 4. Rail & Drawer Geometry Card
                PurahSettingsCard(title: "layout.geometry.title".localized, icon: "ruler.fill") {
                    VStack(spacing: 16) {
                        // Rail bar width
                        PurahThemedSliderRow(
                            title: "layout.geometry.railWidth.title".localized,
                            subtitle: "Physical trigger bezel thickness (4px ~ 16px)",
                            value: Binding(
                                get: { store.railBarWidth },
                                set: {
                                    store.railBarWidth = $0
                                    store.savePersistentState()
                                    store.onWindowsRebuildNeeded?()
                                }
                            ),
                            range: 4.0...16.0,
                            step: 1.0,
                            valueBadgeText: "\(Int(store.railBarWidth)) px"
                        )

                        Divider()
                            .background(palette.borderColor.opacity(0.3))

                        // Drawer extrusion width mode
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("layout.geometry.drawerWidth.title".localized)
                                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                        .foregroundColor(tokens.hudPrimaryInk)
                                    Text("simulator.widthMode".localized)
                                        .font(.caption2)
                                        .foregroundColor(tokens.hudSecondaryInk)
                                }
                                Spacer()
                                PurahThemedSegmentedPicker(
                                    options: DrawerWidthMode.allCases,
                                    selection: Binding(
                                        get: { store.drawerWidthMode },
                                        set: {
                                            store.drawerWidthMode = $0
                                            store.savePersistentState()
                                        }
                                    ),
                                    titleForOption: { $0.localizedDisplayName }
                                )
                                .frame(width: 170)
                            }

                            if store.drawerWidthMode == .fixed {
                                PurahThemedSliderRow(
                                    title: "layout.geometry.fixedLength.title".localized,
                                    value: Binding(
                                        get: { store.fixedDrawerWidth },
                                        set: {
                                            store.fixedDrawerWidth = $0
                                            store.savePersistentState()
                                        }
                                    ),
                                    range: 220.0...330.0,
                                    step: 5.0,
                                    valueBadgeText: "\(Int(store.fixedDrawerWidth)) px"
                                )
                            } else {
                                Text("layout.geometry.adaptiveSubtitle".localized)
                                    .font(.caption2)
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                        }
                    }
                }

                // Frontmost-App Profile Switching sits last: it is a
                // once-in-a-while mapping, and the rail simulator above is what
                // the Layout tab is opened for. Keeping it up top pushed the
                // thing people actually came to see below the fold.
                appProfileSwitchCard(store: store, palette: palette)
                    .padding(.top, 8)
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 560)
    }

    // MARK: - Unified Elastic & Multi-Page Card
    private var overflowStrategyCard: some View {
        let palette = theme.palette

        return PurahSettingsCard(title: "overflow.card.title".localized, icon: "rectangle.expand.vertical") {
            VStack(alignment: .leading, spacing: 14) {
                // Toggle 1: Dynamic Breathing
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: store.isDynamicBreathingEnabled ? "lungs.fill" : "lungs")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(store.isDynamicBreathingEnabled ? palette.primaryAccent : .secondary)
                        .frame(width: 24, height: 24)
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(store.isDynamicBreathingEnabled ? palette.primaryAccent.opacity(0.16) : tokens.hudPrimaryInk.opacity(0.06))
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        Text("overflow.breathing.toggleTitle".localized)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(tokens.hudPrimaryInk)

                        Text("overflow.breathing.toggleSubtitle".localized)
                            .font(.caption2)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { store.isDynamicBreathingEnabled },
                        set: { store.setDynamicBreathingEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .purahRowAccessibility("overflow.breathing.toggleTitle".localized, detail: "overflow.breathing.toggleSubtitle".localized)
                }

                // Shared Major Pod / Stack manager section (always visible)
                sharedMajorPodToolbar
                    .padding(.top, 2)
            }
        }
    }

    // MARK: - Compact Shared Major Pod Toolbar
    private var sharedMajorPodToolbar: some View {
        let palette = theme.palette

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "square.stack.3d.down.right.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(tokens.warningAccent)

                sharedMajorPodBannerText
                    .layoutPriority(1)

                Spacer(minLength: 8)

                sharedMajorPodButtons(palette: palette)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "square.stack.3d.down.right.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(tokens.warningAccent)

                    sharedMajorPodBannerText
                }

                sharedMajorPodButtons(palette: palette)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tokens.warningAccent.opacity(0.08))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(tokens.warningAccent.opacity(0.4), lineWidth: 1.0)
        )
    }

    private var sharedMajorPodBannerText: some View {
        Text("overflow.majorPod.editorSubtitle".localized)
            .font(.caption2)
            .foregroundColor(tokens.hudSecondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func sharedMajorPodButtons(palette: ThemePalette) -> some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.autoStackMajorPods(for: .left)
                    store.autoStackMajorPods(for: .right)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("overflow.majorPod.autoStack".localized)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(tokens.warningAccent.opacity(0.16))
                .foregroundColor(tokens.warningAccent)
                .cornerRadius(6)
            }
            .buttonStyle(.tactile)

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.resetMajorGroups(for: .left)
                    store.resetMajorGroups(for: .right)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9, weight: .bold))
                    Text("overflow.majorPod.resetIndependent".localized)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(tokens.hudPrimaryInk.opacity(0.08))
                .foregroundColor(tokens.hudPrimaryInk)
                .cornerRadius(6)
            }
            .buttonStyle(.tactile)
        }
    }

    private func majorPodClusters(for edge: MountEdge) -> [[SlotPod]] {
        store.majorPodClusters(for: edge)
    }

    // MARK: - Rail Module Assembly Card
    private var moduleAssemblyCard: some View {
        let palette = theme.palette
        let leftMountedPods = store.pods.filter { $0.isEnabled && $0.edge == .left }.sorted { $0.range.start < $1.range.start }
        let rightMountedPods = store.pods.filter { $0.isEnabled && $0.edge == .right }.sorted { $0.range.start < $1.range.start }
        let mountedCount = leftMountedPods.count + rightMountedPods.count
        let unmountedPods = store.pods.filter { !$0.isEnabled }

        return PurahSettingsCard(title: "layout.moduleAssembly.title".localized, icon: "square.grid.2x2.fill") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("layout.moduleAssembly.subtitle".localized)
                        .font(.caption)
                        .foregroundColor(tokens.hudSecondaryInk)
                    Spacer()
                    Text(String(format: "simulator.mountedCount".localized, mountedCount, store.pods.count))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundColor(palette.primaryAccent)
                }

                // The two physical rails stay side by side at every window size:
                // stacking them reads as one ordered list, not a left/right split.
                HStack(alignment: .top, spacing: 12) {
                    railAssemblyColumn(
                        edge: .left,
                        title: "Left Rail",
                        pods: leftMountedPods,
                        pages: railPages(for: .left)
                    )
                    .frame(minWidth: 0, maxWidth: .infinity)

                    railAssemblyColumn(
                        edge: .right,
                        title: "Right Rail",
                        pods: rightMountedPods,
                        pages: railPages(for: .right)
                    )
                    .frame(minWidth: 0, maxWidth: .infinity)
                }

                // 2. Unmounted Pods Tray (if any exist)
                if !unmountedPods.isEmpty {
                    Divider()
                        .background(palette.borderColor.opacity(0.35))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(format: "simulator.availableToMount".localized, unmountedPods.count))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                            ForEach(unmountedPods) { pod in
                                Button {
                                    withAnimation(PurahMotionPolicy.surface) {
                                        store.togglePodEnabled(id: pod.id)
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "plus.circle.fill")
                                            .font(.system(size: 9.5))
                                            .foregroundColor(tokens.successAccent)

                                        Image(systemName: pod.systemIcon)
                                            .font(.caption2)
                                            .foregroundColor(palette.podColor(for: pod.id, store: store).opacity(0.8))

                                        Text(pod.name)
                                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                            .foregroundColor(tokens.hudSecondaryInk)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(tokens.hudPrimaryInk.opacity(0.03))
                                    .cornerRadius(6)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                                    )
                                }
                                .buttonStyle(.tactile)
                                .help(String(format: "help.mountToRail".localized, pod.name))
                                .accessibilityLabel(String(format: "help.mountToRail".localized, pod.name))
                            }
                        }
                    }
                }
            }
        }
    }

    /// The pages this rail actually shows, in order.
    ///
    /// Taken from the same method the rail windows use, so a page here is a
    /// page there — including one that only exists because the pods did not
    /// fit and overflowed onto it.
    private func railPages(for edge: MountEdge) -> [[SlotPod]] {
        let height = max(Double(store.availableScreenHeight(for: edge)), 600.0)
        return store.paginatedPods(for: edge, totalHeight: height)
    }

    /// One tab per page of this rail: `2·1` is "page 2, one module on it".
    ///
    /// Switching tabs is the same action as flipping the rail, so the only
    /// place a page number is chosen is also the place the page is edited.
    @ViewBuilder
    private func railPageTabs(
        edge: MountEdge,
        pages: [[SlotPod]],
        currentPage: Int,
        palette: ThemePalette
    ) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(pages.enumerated()), id: \.offset) { rank, pagePods in
                let isCurrent = rank == currentPage
                let title = String(format: "simulator.page".localized, rank + 1)

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.setRailPage(rank, for: edge)
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    Text("\(rank + 1)·\(pagePods.count)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(isCurrent ? tokens.primaryAccent.adaptiveInk(for: colorScheme) : .secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isCurrent ? palette.primaryAccent.opacity(0.18) : tokens.hudPrimaryInk.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(palette.primaryAccent.opacity(isCurrent ? 0.55 : 0), lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(title)
                .accessibilityLabel(title)
            }
        }
    }

    @ViewBuilder
    private func railAssemblyColumn(
        edge: MountEdge,
        title: String,
        pods: [SlotPod],
        pages: [[SlotPod]]
    ) -> some View {
        let palette = theme.palette
        let maxExistingPage = max(pods.map(\.pageIndex).max() ?? 0, 1)
        let pageCount = max(pages.count, 1)
        let currentPage = min(max(store.currentRailPage(for: edge), 0), pageCount - 1)
        let pagePodIds = Set((pages.indices.contains(currentPage) ? pages[currentPage] : []).map(\.id))

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: edge == .left ? "arrow.left.to.line" : "arrow.right.to.line")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(palette.primaryAccent)
                Text(title)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                    .fixedSize()

                if pageCount > 1 {
                    railPageTabs(edge: edge, pages: pages, currentPage: currentPage, palette: palette)
                }

                Spacer(minLength: 2)
                Text("\(pods.count)")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .padding(.bottom, 2)

            // Only this page's modules are listed: "第 2 页的那个插件" is found
            // by switching to page 2, not by scanning a list of every page at
            // once. The tab strip above is the switch, and it flips the real
            // rail with it, so the list and the screen never disagree.
            let clusters = majorPodClusters(for: edge)
                .filter { cluster in cluster.contains { pagePodIds.contains($0.id) } }
            ForEach(Array(clusters.enumerated()), id: \.offset) { _, cluster in
                if cluster.count >= 2 {
                    let clusterIds = Set(cluster.map(\.id))
                    let availableToStack = pods.filter { !clusterIds.contains($0.id) }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "shippingbox.fill")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(tokens.warningAccent)
                            Text(String(format: "simulator.sharedMajorSlot".localized, cluster.count))
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundColor(tokens.warningAccent)
                            Spacer()
                        }

                        ForEach(cluster) { pod in
                            assemblyPodRow(
                                pod: pod,
                                railPods: pods,
                                maxExistingPage: maxExistingPage,
                                isStackedInCluster: true
                            )
                        }

                        if !availableToStack.isEmpty {
                            PurahDropdown(
                                entries: availableToStack.map { candidate in
                                    .item(PurahDropdownItem(
                                        id: candidate.id,
                                        title: "Stack \(candidate.name) here",
                                        action: {
                                            withAnimation(PurahMotionPolicy.surface) {
                                                store.addPodToMajorGroup(podId: candidate.id, targetPodId: cluster[0].id)
                                                store.triggerControlHaptic(.alignment)
                                            }
                                        }
                                    ))
                                },
                                presentation: .popover(),
                                panelWidth: 200,
                                panelMaxHeight: 280
                            ) {
                                HStack(spacing: 4) {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.system(size: 8.5, weight: .semibold))
                                    Text("overflow.majorPod.addPlugin".localized)
                                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                        .lineLimit(1)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(tokens.warningAccent.opacity(0.12))
                                .foregroundColor(tokens.warningAccent)
                                .cornerRadius(6)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(tokens.warningAccent.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                )
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.top, 2)
                        }
                    }
                    .padding(8)
                    .background(tokens.warningAccent.opacity(0.08))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(tokens.warningAccent.opacity(0.55), lineWidth: 1.2)
                    )
                } else if let pod = cluster.first {
                    assemblyPodRow(
                        pod: pod,
                        railPods: pods,
                        maxExistingPage: maxExistingPage,
                        isStackedInCluster: false
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func assemblyPodRow(
        pod: SlotPod,
        railPods: [SlotPod],
        maxExistingPage: Int,
        isStackedInCluster: Bool
    ) -> some View {
        let palette = theme.palette
        // Match the name's x-position in `assemblyPodIdentity`: optional stack
        // stripe + the fixed icon column + the two 6pt gaps.
        let controlsIndent: CGFloat = isStackedInCluster ? 29 : 20

        AssemblyRowLayout(controlsIndent: controlsIndent) {
            assemblyPodIdentity(
                pod: pod,
                isStackedInCluster: isStackedInCluster,
                palette: palette
            )

            assemblyPodControls(
                pod: pod,
                railPods: railPods,
                maxExistingPage: maxExistingPage,
                isStackedInCluster: isStackedInCluster,
                palette: palette
            )

            assemblyPodUnmountButton(pod: pod)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tokens.cardFill)
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isStackedInCluster ? tokens.warningAccent.opacity(0.4) : palette.primaryAccent.opacity(0.25), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func assemblyPodIdentity(
        pod: SlotPod,
        isStackedInCluster: Bool,
        palette: ThemePalette
    ) -> some View {
        HStack(spacing: 6) {
            if isStackedInCluster {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(tokens.warningAccent)
                    .frame(width: 3, height: 14)
            }

            Image(systemName: pod.systemIcon)
                .font(.system(size: 12))
                .foregroundColor(palette.podColor(for: pod.id, store: store))
                .frame(width: 14)

            Text(pod.name)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(minWidth: 0, alignment: .leading)
    }

    @ViewBuilder
    private func assemblyPodControls(
        pod: SlotPod,
        railPods: [SlotPod],
        maxExistingPage: Int,
        isStackedInCluster: Bool,
        palette: ThemePalette
    ) -> some View {
        AssemblyControlsLayout() {
            assemblyPodPageControl(pod: pod, maxExistingPage: maxExistingPage, palette: palette)
            assemblyPodStackControl(
                pod: pod,
                railPods: railPods,
                isStackedInCluster: isStackedInCluster
            )
            assemblyPodReorderButtons(pod: pod, palette: palette)
            assemblyPodTransferButton(pod: pod, palette: palette)
        }
    }

    private func assemblyPodPageControl(
        pod: SlotPod,
        maxExistingPage: Int,
        palette: ThemePalette
    ) -> some View {
        let lastPage = max(maxExistingPage, 2)
        var entries: [PurahDropdownEntry] = (0...lastPage).map { pageIndex in
            .item(PurahDropdownItem(
                id: "page-\(pageIndex)",
                title: "Page \(pageIndex + 1)",
                isSelected: pod.pageIndex == pageIndex,
                action: {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.setPodPage(id: pod.id, pageIndex: pageIndex)
                    }
                }
            ))
        }
        entries.append(.separator("page-new"))
        entries.append(.item(PurahDropdownItem(
            id: "page-new-\(maxExistingPage + 1)",
            title: "+ New Page (P\(maxExistingPage + 2))",
            showsCheckmark: false,
            action: {
                withAnimation(PurahMotionPolicy.surface) {
                    store.setPodPage(id: pod.id, pageIndex: maxExistingPage + 1)
                }
            }
        )))

        return PurahDropdown(
            entries: entries,
            presentation: .popover(),
            panelWidth: 160,
            panelMaxHeight: 260
        ) {
            HStack(spacing: 3) {
                Image(systemName: "doc.text")
                    .font(.system(size: 8.5))
                Text(String(format: "simulator.page".localized, pod.pageIndex + 1))
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(palette.primaryAccent.opacity(0.12))
            .foregroundColor(palette.primaryAccent)
            .cornerRadius(5)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(String(format: "help.assignPage".localized, pod.name))
        .accessibilityLabel(String(format: "help.assignPage".localized, pod.name))
    }

    @ViewBuilder
    private func assemblyPodStackControl(
        pod: SlotPod,
        railPods: [SlotPod],
        isStackedInCluster: Bool
    ) -> some View {
        let otherPods = railPods.filter { $0.id != pod.id }

        if isStackedInCluster {
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.splitPodFromMajorGroup(id: pod.id)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Image(systemName: "scissors")
                    .font(.system(size: 8.5, weight: .bold))
                    .frame(width: 20, height: 20)
                    .background(tokens.warningAccent.opacity(0.18))
                    .foregroundColor(tokens.warningAccent)
                    .cornerRadius(5)
            }
            .buttonStyle(.tactile)
            .fixedSize(horizontal: true, vertical: false)
            .help(String(format: "help.unstackNamed".localized, pod.name))
            .accessibilityLabel(String(format: "help.unstackNamed".localized, pod.name))
        } else if !otherPods.isEmpty {
            PurahDropdown(
                entries: otherPods.map { otherPod in
                    .item(PurahDropdownItem(
                        id: otherPod.id,
                        title: "Stack with \(otherPod.name)",
                        action: {
                            withAnimation(PurahMotionPolicy.surface) {
                                store.addPodToMajorGroup(podId: otherPod.id, targetPodId: pod.id)
                                store.triggerControlHaptic(.alignment)
                            }
                        }
                    ))
                },
                presentation: .popover(),
                panelWidth: 190,
                panelMaxHeight: 280
            ) {
                HStack(spacing: 3) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 8.5, weight: .bold))
                    Text("simulator.stackWith".localized)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(tokens.warningAccent.opacity(0.14))
                .foregroundColor(tokens.warningAccent)
                .cornerRadius(5)
            }
            .fixedSize(horizontal: true, vertical: false)
            .help(String(format: "help.stackWithModule".localized, pod.name))
            .accessibilityLabel(String(format: "help.stackWithModule".localized, pod.name))
        } else {
            // A stable fourth slot: the controls layout reads page / stack /
            // reorder / transfer by position, so this must not collapse into
            // an `EmptyView` and shift the trailing pair.
            Color.clear
                .frame(width: 0, height: 0)
        }
    }

    @ViewBuilder
    private func assemblyPodReorderButtons(
        pod: SlotPod,
        palette: ThemePalette
    ) -> some View {
        HStack(spacing: 6) {
            if store.canMovePod(id: pod.id, direction: .up) {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.movePodInOrder(id: pod.id, direction: .up)
                    }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .frame(width: 20, height: 20)
                        .background(tokens.hudPrimaryInk.opacity(0.08))
                        .cornerRadius(4)
                }
                .buttonStyle(.tactile)
                .help(String(format: "help.moveUpNamed".localized, pod.name))
                .accessibilityLabel(String(format: "help.moveUpNamed".localized, pod.name))
            }

            if store.canMovePod(id: pod.id, direction: .down) {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.movePodInOrder(id: pod.id, direction: .down)
                    }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .frame(width: 20, height: 20)
                        .background(tokens.hudPrimaryInk.opacity(0.08))
                        .cornerRadius(4)
                }
                .buttonStyle(.tactile)
                .help(String(format: "help.moveDownNamed".localized, pod.name))
                .accessibilityLabel(String(format: "help.moveDownNamed".localized, pod.name))
            }
        }
    }

    private func assemblyPodTransferButton(
        pod: SlotPod,
        palette: ThemePalette
    ) -> some View {
        Button {
            withAnimation(PurahMotionPolicy.surface) {
                store.movePod(id: pod.id, to: pod.edge == .left ? .right : .left)
            }
        } label: {
            Image(systemName: pod.edge == .left ? "arrow.right" : "arrow.left")
                .font(.system(size: 8.5, weight: .bold))
                .frame(width: 20, height: 20)
                .background(palette.primaryAccent.opacity(0.15))
                .foregroundColor(palette.primaryAccent)
                .cornerRadius(4)
        }
        .buttonStyle(.tactile)
        .fixedSize(horizontal: true, vertical: false)
        .help(String(format: "help.moveOtherRail".localized, pod.name, pod.edge == .left ? "Right" : "Left"))
        .accessibilityLabel(String(format: "help.moveOtherRail".localized, pod.name, pod.edge == .left ? "Right" : "Left"))
    }

    private func assemblyPodUnmountButton(pod: SlotPod) -> some View {
        Button {
            withAnimation(PurahMotionPolicy.surface) {
                store.togglePodEnabled(id: pod.id)
            }
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(tokens.dangerAccent.opacity(0.85))
        }
        .buttonStyle(.tactile)
        .help(String(format: "help.unmountFromRail".localized, pod.name))
        .accessibilityLabel(String(format: "help.unmountFromRail".localized, pod.name))
    }

    // MARK: - Context Profiles

    /// Named whole-layout snapshots.
    ///
    /// Placed at the top of the Layout tab because it acts on the entire
    /// arrangement rather than on one control, and a person reaching for it is
    /// usually about to rearrange everything.
    @ViewBuilder
    private var contextProfilesCard: some View {
        let palette = theme.palette
        let profiles = store.contextProfiles

        PurahSettingsCard(title: "profile.card.title".localized, icon: "square.stack.3d.up.fill") {
            VStack(alignment: .leading, spacing: 12) {
                Text("profile.card.subtitle".localized)
                    .font(.caption2)
                    .foregroundColor(tokens.hudSecondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                if profiles.profiles.isEmpty {
                    Text("profile.empty".localized)
                        .font(.caption2)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 8) {
                        ForEach(profiles.profiles) { profile in
                            profileRow(profile: profile, isActive: profiles.activeProfileId == profile.id, palette: palette)
                        }
                    }
                }

                Divider()
                    .background(palette.borderColor.opacity(0.2))

                HStack(spacing: 8) {
                    TextField("profile.newPlaceholder".localized, text: $newProfileName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .frame(maxWidth: 200)

                    Button {
                        let name = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.saveProfile(named: name.isEmpty
                                          ? "profile.defaultName".localized
                                          : name)
                        newProfileName = ""
                        store.triggerControlHaptic(.alignment)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 10.5))
                            Text("profile.saveCurrent".localized)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(tokens.controlFill)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(palette.borderColor.opacity(0.25), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.tactile)
                    .accessibilityLabel("profile.saveCurrent".localized)

                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private func profileRow(profile: ContextProfile, isActive: Bool, palette: ThemePalette) -> some View {
        let isRenaming = renamingProfileId == profile.id
        // Two different questions, deliberately answered separately:
        // `isActive` is "this is the profile you last saved or applied", and
        // `matchesLayout` is "the rail right now looks exactly like this".
        // Only the second one makes Apply a no-op, and it is the only one that
        // should ever look like a completed state.
        let matchesLayout = store.layoutMatches(profile: profile)
        HStack(spacing: 8) {
            Image(systemName: matchesLayout ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 11))
                .foregroundColor(matchesLayout ? palette.primaryAccent : palette.borderColor.opacity(0.5))

            VStack(alignment: .leading, spacing: 1) {
                if isRenaming {
                    // Commit on Return; the store rejects empty and duplicate
                    // names, so a bad entry leaves the old name in place rather
                    // than producing an unnamed profile.
                    TextField("profile.namePlaceholder".localized, text: Binding(
                        get: { profile.name },
                        set: { store.renameProfile(id: profile.id, to: $0) }
                    ), onCommit: { renamingProfileId = nil })
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .frame(maxWidth: 180)
                } else {
                    HStack(spacing: 5) {
                        Text(profile.name)
                            .font(.system(size: 11.5, weight: matchesLayout ? .semibold : .medium, design: .rounded))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .lineLimit(1)
                        if matchesLayout {
                            Text("profile.current".localized)
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(palette.primaryAccent)
                        } else if isActive {
                            // Applied earlier, edited since. Worth saying,
                            // because the row would otherwise look identical
                            // to one that still matches.
                            Text("profile.modified".localized)
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                    }
                }
                Text(profile.summary)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
            }

            Spacer()

            if isRenaming {
                Button("profile.done".localized) { renamingProfileId = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(palette.primaryAccent)
            } else {
                // Apply stays enabled even on the active profile. The active
                // mark only says which profile was last saved or applied — the
                // user may have rearranged the rail since, and that is exactly
                // when they reach for Apply. Greying it out here made a saved
                // profile impossible to restore.
                Button("profile.apply".localized) {
                    store.applyProfile(id: profile.id)
                    store.triggerControlHaptic(.alignment)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(palette.primaryAccent)

                Button("profile.update".localized) {
                    store.updateProfile(id: profile.id)
                    store.triggerControlHaptic(.alignment)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundColor(tokens.hudSecondaryInk)

                Button {
                    renamingProfileId = profile.id
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("profile.rename".localized)

                Button {
                    store.deleteProfile(id: profile.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("profile.delete".localized)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tokens.hudPrimaryInk.opacity(matchesLayout ? 0.05 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(
                    matchesLayout ? palette.primaryAccent.opacity(0.4) : palette.borderColor.opacity(0.2),
                    lineWidth: matchesLayout ? 1.2 : 0.8
                )
        )
    }

    // MARK: - Frontmost-app profile switching

    /// The whitelist half of the feature: which app gets which profile, and
    /// what everything else falls back to.
    ///
    /// The unit is the profile, so there is nothing to configure per app beyond
    /// picking one — the arrangement itself was already described by the
    /// profiles card directly above.
    @ViewBuilder
    private func appProfileSwitchCard(store: PurahWorkspaceStore, palette: ThemePalette) -> some View {
        PurahSettingsCard(title: "layout.appProfile.card".localized, icon: "macwindow.on.rectangle") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(
                    get: { store.isAppProfileSwitchingEnabled },
                    set: { newValue in
                        store.isAppProfileSwitchingEnabled = newValue
                        store.savePersistentState()
                        if newValue {
                            AppProfileSwitchService.shared.applyRememberedAppResolution()
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("layout.appProfile.toggle".localized)
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("layout.appProfile.description".localized)
                            .font(.caption2)
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if store.isAppProfileSwitchingEnabled {
                    VStack(alignment: .leading, spacing: 10) {
                        defaultProfileRow(store: store, palette: palette)
                        appWhitelistList(store: store, palette: palette)
                        HStack {
                            addAppMenu(store: store, palette: palette)
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func defaultProfileRow(store: PurahWorkspaceStore, palette: ThemePalette) -> some View {
        let profiles = store.contextProfiles.profiles
        let current = store.contextProfiles.defaultProfileId
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("layout.appProfile.default".localized)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)
                    Text("layout.appProfile.default.subtitle".localized)
                        .font(.caption2)
                        .foregroundColor(tokens.hudSecondaryInk)
                }

                Spacer()

                // The themed picker, not a stock `Picker(.menu)`: a native
                // popup renders as the one grey NSPopUpButton on a page of
                // themed controls, which reads as a bug rather than a choice.
                PurahThemedMenuPicker(
                    options: [UUID?.none] + profiles.map { Optional($0.id) },
                    selection: Binding<UUID?>(
                        get: { current },
                        set: { store.setDefaultProfile(id: $0) }
                    ),
                    titleForOption: { id in
                        guard let id, let profile = profiles.first(where: { $0.id == id }) else {
                            return "layout.appProfile.default.unset".localized
                        }
                        return profile.name
                    }
                )
                .disabled(profiles.isEmpty)
            }

            if current == nil || store.contextProfiles.defaultProfile == nil {
                // Without a fallback, every app off the list would leave the
                // last layout in place and the feature would look broken.
                Text("layout.appProfile.default.required".localized)
                    .font(.caption2)
                    .foregroundColor(tokens.warningAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Every app with a profile, one row each.
    ///
    /// Flat rather than grouped by profile even though the model is
    /// profile → apps: a row is one decision ("what does *this* app get"), and
    /// the number of rows is the number of apps instead of profiles plus apps.
    @ViewBuilder
    private func appWhitelistList(store: PurahWorkspaceStore, palette: ThemePalette) -> some View {
        let bundleIds = orderedWhitelistedApps(store: store)
        if bundleIds.isEmpty {
            Text("layout.appProfile.empty".localized)
                .font(.caption2)
                .foregroundColor(tokens.hudSecondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // One boxed row per app, the same row treatment the profiles card
            // above uses: two row idioms inside one settings window is exactly
            // the kind of drift this pass is meant to remove.
            VStack(spacing: 6) {
                ForEach(bundleIds, id: \.self) { bundleId in
                    appWhitelistRow(bundleId: bundleId, store: store, palette: palette)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(tokens.hudPrimaryInk.opacity(0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(palette.borderColor.opacity(0.2), lineWidth: 0.8)
                        )
                }
            }
        }
    }

    /// Whitelisted bundle ids in the order a person reads them: by app name.
    ///
    /// An app that is no longer installed still sorts by its bundle id, so a
    /// rule for a deleted app stays visible and removable instead of silently
    /// disappearing.
    private func orderedWhitelistedApps(store: PurahWorkspaceStore) -> [String] {
        store.contextProfiles.triggers
            .compactMap { $0.key.appBundleId }
            .sorted { lhs, rhs in
                AppIdentity.displayName(forBundleId: lhs)
                    .localizedStandardCompare(AppIdentity.displayName(forBundleId: rhs)) == .orderedAscending
            }
    }

    @ViewBuilder
    private func appWhitelistRow(bundleId: String, store: PurahWorkspaceStore, palette: ThemePalette) -> some View {
        let profiles = store.contextProfiles.profiles
        let assigned = store.contextProfiles.profileId(forApp: bundleId)
        let displayName = AppIdentity.displayName(forBundleId: bundleId)
        let isInstalled = AppIdentity.runningApp(forBundleId: bundleId) != nil
            || AppIdentity.icon(forBundleId: bundleId) != nil

        HStack(spacing: 8) {
            if let icon = AppIdentity.icon(forBundleId: bundleId) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11))
                    .foregroundColor(tokens.hudSecondaryInk)
            }

            VStack(alignment: .leading, spacing: 1) {
                // Same type as the profile rows above: 11.5 semibold name over a
                // 9pt monospaced identifier.
                Text(displayName)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(bundleId)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !isInstalled {
                        Text("layout.appProfile.notInstalled".localized)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(tokens.warningAccent)
                    }
                }
            }

            Spacer()

            // The picker *is* the relationship: an app maps to one profile, and
            // changing it here is how the mapping moves.
            if let selectionId = assigned ?? profiles.first?.id {
                PurahThemedMenuPicker(
                    options: profiles.map(\.id),
                    selection: Binding<UUID>(
                        get: { selectionId },
                        set: { newValue in
                            store.assignApp(bundleId: bundleId, to: newValue)
                            AppProfileSwitchService.shared.applyRememberedAppResolution()
                        }
                    ),
                    titleForOption: { id in
                        profiles.first { $0.id == id }?.name ?? "—"
                    }
                )
            }

            Button {
                store.removeAppTrigger(bundleId: bundleId)
                AppProfileSwitchService.shared.applyRememberedAppResolution()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .buttonStyle(.plain)
            .help("layout.appProfile.remove".localized)
            .accessibilityLabel("layout.appProfile.remove".localized)
        }
    }

    /// Adds an app to a profile, from the apps that are running or from disk.
    ///
    /// Running apps alone would make it impossible to configure an app before
    /// opening it — which is exactly when you think of doing so.
    @ViewBuilder
    private func addAppMenu(store: PurahWorkspaceStore, palette: ThemePalette) -> some View {
        let profiles = store.contextProfiles.profiles
        if !profiles.isEmpty {
            PurahDropdown(
                entries: addAppEntries(store: store, profiles: profiles),
                presentation: .popover(),
                panelWidth: 210,
                panelMaxHeight: 300
            ) {
                HStack(spacing: 4) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 10.5))
                    Text("layout.appProfile.add".localized)
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(tokens.controlFill)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.borderColor.opacity(0.25), lineWidth: 1)
                )
            }
            .fixedSize()
            .accessibilityLabel("layout.appProfile.add".localized)
        }
    }

    private func addAppEntries(
        store: PurahWorkspaceStore,
        profiles: [ContextProfile]
    ) -> [PurahDropdownEntry] {
        let listed = Set(orderedWhitelistedApps(store: store))
        let running = AppIdentity.runningAppCandidates()
        var entries: [PurahDropdownEntry] = running.map { (candidate: AppCandidate) -> PurahDropdownEntry in
            .item(PurahDropdownItem(
                id: candidate.bundleId,
                title: candidate.name,
                isDisabled: listed.contains(candidate.bundleId),
                showsCheckmark: false,
                children: profiles.map { profile in
                    .item(PurahDropdownItem(
                        id: "\(candidate.bundleId)-\(profile.id)",
                        title: profile.name,
                        showsCheckmark: false,
                        action: { addApp(candidate.bundleId, to: profile.id, store: store) }
                    ))
                }
            ))
        }
        if !running.isEmpty {
            entries.append(.separator("app-add-installed"))
        }
        entries.append(.item(PurahDropdownItem(
            id: "app-add-installed",
            title: "layout.appProfile.chooseInstalled".localized,
            showsCheckmark: false,
            action: { chooseAppFromDisk(store: store) }
        )))
        return entries
    }

    private func addApp(_ bundleId: String, to profileId: UUID, store: PurahWorkspaceStore) {
        store.assignApp(bundleId: bundleId, to: profileId)
        AppProfileSwitchService.shared.applyRememberedAppResolution()
    }

    /// Picks any installed `.app`, whether or not it is running.
    private func chooseAppFromDisk(store: PurahWorkspaceStore) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "layout.appProfile.chooseInstalled.prompt".localized
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleId = Bundle(url: url)?.bundleIdentifier else { return }

        let profiles = store.contextProfiles.profiles
        // A brand-new app has no mapping yet; put it on the default profile,
        // which is the one it would have landed on anyway.
        let target = store.contextProfiles.defaultProfileId ?? profiles.first?.id
        guard let target else { return }
        addApp(bundleId, to: target, store: store)
    }
}

/// One assembly row: identity, controls group, unmount.
///
/// A row is one line only when its own three children fit there; otherwise the
/// controls move to a second line under the identity. Deciding from the row's
/// content — rather than from the rail column's width — is what lets a short
/// row stay on one line in a narrow column. A `Layout` measures the children
/// directly, so the menus are not rebuilt for candidate arrangements the way
/// they were under nested `ViewThatFits`.
private struct AssemblyRowLayout: Layout {
    let controlsIndent: CGFloat
    private let spacing: CGFloat = 8
    private let lineSpacing: CGFloat = 6

    struct Cache {
        var width: CGFloat = -1
        var identity: CGSize = .zero
        var controls: CGSize = .zero
        var unmount: CGSize = .zero
        var narrowControls: CGSize = .zero
        var narrowIdentity: CGSize = .zero
        var isWide = true
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.width = -1
    }

    private func measure(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        guard cache.width != width else { return }
        cache.width = width
        cache.identity = subviews[0].sizeThatFits(.unspecified)
        cache.controls = subviews[1].sizeThatFits(.unspecified)
        cache.unmount = subviews[2].sizeThatFits(.unspecified)
        cache.isWide = cache.identity.width + cache.controls.width
            + cache.unmount.width + spacing * 2 <= width
        if !cache.isWide, width.isFinite {
            let identityWidth = max(width - cache.unmount.width - spacing, 0)
            cache.narrowIdentity = subviews[0].sizeThatFits(
                ProposedViewSize(width: identityWidth, height: nil)
            )
            let controlsWidth = max(width - controlsIndent, 0)
            cache.narrowControls = subviews[1].sizeThatFits(
                ProposedViewSize(width: controlsWidth, height: nil)
            )
        }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        let width = proposal.width ?? .infinity
        measure(width: width, subviews: subviews, cache: &cache)

        if cache.isWide {
            let idealWidth = cache.identity.width + cache.controls.width
                + cache.unmount.width + spacing * 2
            return CGSize(
                width: proposal.width ?? idealWidth,
                height: max(
                    cache.identity.height,
                    cache.controls.height,
                    cache.unmount.height
                )
            )
        }

        let firstLineHeight = max(cache.narrowIdentity.height, cache.unmount.height)
        let idealWidth = max(
            cache.narrowIdentity.width + spacing + cache.unmount.width,
            controlsIndent + cache.narrowControls.width
        )
        return CGSize(
            width: proposal.width ?? idealWidth,
            height: firstLineHeight + lineSpacing + cache.narrowControls.height
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        measure(width: bounds.width, subviews: subviews, cache: &cache)

        if cache.isWide {
            let midY = bounds.midY
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: midY - cache.identity.height / 2),
                proposal: ProposedViewSize(
                    width: cache.identity.width,
                    height: cache.identity.height
                )
            )
            subviews[2].place(
                at: CGPoint(x: bounds.maxX - cache.unmount.width, y: midY - cache.unmount.height / 2),
                proposal: ProposedViewSize(
                    width: cache.unmount.width,
                    height: cache.unmount.height
                )
            )
            subviews[1].place(
                at: CGPoint(
                    x: bounds.maxX - cache.unmount.width - spacing - cache.controls.width,
                    y: midY - cache.controls.height / 2
                ),
                proposal: ProposedViewSize(
                    width: cache.controls.width,
                    height: cache.controls.height
                )
            )
            return
        }

        let firstLineHeight = max(cache.narrowIdentity.height, cache.unmount.height)
        subviews[0].place(
            at: bounds.origin,
            proposal: ProposedViewSize(
                width: max(bounds.width - cache.unmount.width - spacing, 0),
                height: cache.narrowIdentity.height
            )
        )
        subviews[2].place(
            at: CGPoint(
                x: bounds.maxX - cache.unmount.width,
                y: bounds.minY + (firstLineHeight - cache.unmount.height) / 2
            ),
            proposal: ProposedViewSize(
                width: cache.unmount.width,
                height: cache.unmount.height
            )
        )
        subviews[1].place(
            at: CGPoint(
                x: bounds.minX + controlsIndent,
                y: bounds.minY + firstLineHeight + lineSpacing
            ),
            proposal: ProposedViewSize(
                width: max(bounds.width - controlsIndent, 0),
                height: cache.narrowControls.height
            )
        )
    }
}

/// The page / stack / reorder / transfer group.
///
/// One line when the group's ideal width fits the width it is given, with the
/// flexible gap before reorder + transfer exactly where the old wide `HStack`
/// had its `Spacer`. Otherwise the old narrow split: page + stack, then
/// reorder + transfer.
private struct AssemblyControlsLayout: Layout {
    private let spacing: CGFloat = 6
    private let minimumCenterGap: CGFloat = 2

    struct Cache {
        var width: CGFloat = -1
        var sizes: [CGSize] = []
        var isOneLine = true
        var oneLineWidth: CGFloat = 0
        var twoLineSize: CGSize = .zero
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.width = -1
    }

    private func measure(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        guard cache.width != width else { return }
        cache.width = width
        cache.sizes = subviews.indices.map { subviews[$0].sizeThatFits(.unspecified) }

        let visible = cache.sizes.filter { $0.width > 0.5 }
        let idealWidth = visible.reduce(0) { $0 + $1.width }
            + spacing * CGFloat(max(visible.count - 1, 0))
            + minimumCenterGap
        let idealHeight = visible.map(\.height).max() ?? 0

        if width.isFinite, idealWidth > width {
            let firstHeights = [cache.sizes[0].height, cache.sizes[1].height]
            let secondHeights = [cache.sizes[2].height, cache.sizes[3].height]
            cache.isOneLine = false
            cache.twoLineSize = CGSize(
                width: width,
                height: (firstHeights.max() ?? 0) + spacing + (secondHeights.max() ?? 0)
            )
        } else {
            cache.isOneLine = true
            cache.oneLineWidth = idealWidth
            cache.twoLineSize = CGSize(width: idealWidth, height: idealHeight)
        }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        let width = proposal.width ?? .infinity
        measure(width: width, subviews: subviews, cache: &cache)
        if cache.isOneLine {
            return CGSize(
                width: proposal.width ?? cache.oneLineWidth,
                height: cache.sizes.map(\.height).max() ?? 0
            )
        }
        return cache.twoLineSize
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        measure(width: bounds.width, subviews: subviews, cache: &cache)

        if cache.isOneLine {
            let midY = bounds.midY

            var leadingX = bounds.minX
            for index in [0, 1] where cache.sizes[index].width > 0.5 {
                let size = cache.sizes[index]
                subviews[index].place(
                    at: CGPoint(x: leadingX, y: midY - size.height / 2),
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                leadingX += size.width + spacing
            }

            var trailingX = bounds.maxX
            for index in [3, 2] where cache.sizes[index].width > 0.5 {
                let size = cache.sizes[index]
                trailingX -= size.width
                subviews[index].place(
                    at: CGPoint(x: trailingX, y: midY - size.height / 2),
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                trailingX -= spacing
            }
            return
        }

        let firstHeights = [cache.sizes[0].height, cache.sizes[1].height]
        let secondHeights = [cache.sizes[2].height, cache.sizes[3].height]
        let firstLineHeight = firstHeights.max() ?? 0

        var firstX = bounds.minX
        for index in [0, 1] where cache.sizes[index].width > 0.5 {
            let size = cache.sizes[index]
            subviews[index].place(
                at: CGPoint(
                    x: firstX,
                    y: bounds.minY + (firstLineHeight - size.height) / 2
                ),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            firstX += size.width + spacing
        }

        var secondX = bounds.minX
        let secondY = bounds.minY + firstLineHeight + spacing
        let secondLineHeight = secondHeights.max() ?? 0
        for index in [2, 3] where cache.sizes[index].width > 0.5 {
            let size = cache.sizes[index]
            subviews[index].place(
                at: CGPoint(
                    x: secondX,
                    y: secondY + (secondLineHeight - size.height) / 2
                ),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            secondX += size.width + spacing
        }
    }
}
