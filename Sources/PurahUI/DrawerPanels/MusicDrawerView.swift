// Sources/PurahUI/DrawerPanels/MusicDrawerView.swift
import SwiftUI
import AppKit
import CoreAudio
import PurahCore

public struct MusicDrawerView: View {
    public let state: MusicPluginState
    public let store: PurahWorkspaceStore

    @State private var isBackwardHovered: Bool = false
    @State private var isForwardHovered: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var scrubbedProgress: Double = 0.0
    @State private var showsRemainingTime: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var musicColor: Color {
        palette.podInkColor(for: "music", store: store, colorScheme: colorScheme)
    }

    public init(state: MusicPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "music") as? MusicPlugin)?.state ?? MusicPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        Group {
            if hasKnownTrack {
                playerBody
            } else {
                notPlayingView
            }
        }
        .onAppear {
            state.mount(store: store)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            state.syncService.setDrawerExpanded(true, store: store)
        }
        .onDisappear {
            state.syncService.setDrawerExpanded(false, store: store)
        }
    }

    private var hasKnownTrack: Bool {
        !store._musicTrack.title.isEmpty || !state.track.title.isEmpty
    }

    /// The drawer and the rail tell the same truth: no track means there is
    /// nothing to pause, so the transport is replaced by a door to the player.
    private var notPlayingView: some View {
        let launchTarget = state.preferredLaunchTarget(store: store)
        let launchTitle = String(format: "music.openNamedPlayer".localized, launchTarget.displayName)
        return VStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(musicColor.opacity(0.85))

            Text("music.notPlaying".localized)
                .font(tokens.bodyFont(size: 11, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)

            Button {
                state.launchPreferredPlayer(store: store)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 10, weight: .bold))
                    Text(launchTitle)
                        .font(tokens.bodyFont(size: 10.5, weight: .bold))
                }
                .foregroundColor(musicColor.contrastingSolidInk)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(musicColor)
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
            }
            .buttonStyle(.tactile)
            .help(launchTitle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var playerBody: some View {
        let isPlaying = state.isPlaying

        return TimelineView(.periodic(from: .now, by: (isPlaying && !reduceMotion) ? 0.5 : (isPlaying ? 1.0 : 60.0))) { _ in
            let liveCurrentSec = state.track.calculatedCurrentTime
            let liveProgress = state.track.calculatedProgress

            let displayProgress = isScrubbing ? scrubbedProgress : liveProgress
            let displaySec = isScrubbing ? (scrubbedProgress * max(state.track.durationSeconds, 1.0)) : liveCurrentSec

            // Thresholds are content-area heights, matching the tier builders.
            // They describe how much room the player body has, not the pod slot.
            PurahAdaptiveTierDrawer(
                tiers: [
                    PurahAdaptiveTier(id: "compact", minHeight: 0),
                    PurahAdaptiveTier(id: "standard", minHeight: 145),
                    PurahAdaptiveTier(id: "immersive", minHeight: 215)
                ]
            ) { tier, h in
                AnyView(
                    tierBody(
                        tier.id,
                        displayProgress: displayProgress,
                        displaySec: displaySec,
                        isPlaying: isPlaying,
                        availableHeight: h
                    )
                )
            }
        }
        .purahContextMenu(store: store) {
            let activeTrack = !state.track.title.isEmpty ? state.track : store._musicTrack
            guard let payload = MusicPlugin.handoffPayload(for: activeTrack) else { return [] }
            let sourceName = MusicPlugin.normalizedSourceDisplayName(
                sourceApp: activeTrack.sourceApp,
                bundleId: activeTrack.sourceBundleId
            )
            var entries: [PurahDropdownEntry] = [
                .item(PurahDropdownItem(
                    id: "music-toggle-play",
                    title: "music.playPause".localized,
                    systemImage: activeTrack.isPlaying ? "pause.fill" : "play.fill",
                    showsCheckmark: false
                ) {
                    store.triggerControlHaptic(.alignment)
                    state.togglePlayPause(store: store)
                }),
                .item(PurahDropdownItem(
                    id: "music-open-player",
                    title: String(format: "music.openNamedPlayer".localized, sourceName.isEmpty ? "Music" : sourceName),
                    systemImage: "arrow.up.forward.app",
                    showsCheckmark: false
                ) {
                    activateMusicPlayerApp()
                }),
                .separator("music-copy-sep"),
                .item(PurahDropdownItem(
                    id: "music-copy-track",
                    title: "ai.action.copy".localized,
                    systemImage: "doc.on.doc",
                    showsCheckmark: false
                ) {
                    if let text = payload.text {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                    }
                })
            ]
            if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
                entries.append(.separator("music-handoff-sep"))
                entries.append(sendTo)
            }
            return entries
        }
    }

    @ViewBuilder
    private func tierBody(
        _ tierId: String,
        displayProgress: Double,
        displaySec: Double,
        isPlaying: Bool,
        availableHeight: CGFloat
    ) -> some View {
        switch tierId {
        case "compact":
            compactCapsuleView(displayProgress: displayProgress, displaySec: displaySec, isPlaying: isPlaying, availableHeight: availableHeight)
        case "immersive":
            immersiveVinylView(displayProgress: displayProgress, displaySec: displaySec, isPlaying: isPlaying, availableHeight: availableHeight)
        default:
            classicStudioView(displayProgress: displayProgress, displaySec: displaySec, isPlaying: isPlaying, availableHeight: availableHeight)
        }
    }

    // MARK: - Tier 1: Compact Capsule Layout (< 145pt)
    @ViewBuilder
    private func compactCapsuleView(displayProgress: Double, displaySec: Double, isPlaying: Bool, availableHeight: CGFloat = 100.0) -> some View {
        if availableHeight < 66.0 {
            // Ultra-Flat Single-Row Mode (26pt ~ 65pt inner height): Transport Controls ALWAYS visible on Row 1
            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    Button {
                        activateMusicPlayerApp()
                    } label: {
                        HStack(spacing: 6) {
                            artworkThumbnail(size: 22, cornerRadius: CGFloat(tokens.geometry.controlRadius))

                            VStack(alignment: .leading, spacing: 0) {
                                Text(state.track.title)
                                    .font(tokens.displayFont(size: 10.5, weight: .bold))
                                    .tracking(tokens.titleTracking)
                                    .foregroundColor(tokens.hudPrimaryInk)
                                    .lineLimit(1)

                                if availableHeight >= 34.0 {
                                    Text(state.track.artist)
                                        .font(tokens.bodyFont(size: 8.5, weight: .medium))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .help("music.activatePlayer".localized)

                    Spacer(minLength: 4)

                    // Inline Transport Controls right on Row 1
                    HStack(spacing: 3) {
                        Button {
                            store.triggerControlHaptic(.alignment)
                            state.previousTrack(store: store)
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("music.previous".localized)
                        .accessibilityLabel("music.previous".localized)

                        Button {
                            store.triggerControlHaptic(.alignment)
                            state.togglePlayPause(store: store)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(musicColor.opacity(0.20))
                                    .frame(width: 24, height: 24)

                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(musicColor)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        }
                        .buttonStyle(HeroPlayPauseButtonStyle())
                        .help("music.playPause".localized)
                        .accessibilityLabel("music.playPause".localized)

                        Button {
                            store.triggerControlHaptic(.alignment)
                            state.nextTrack(store: store)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("music.next".localized)
                        .accessibilityLabel("music.next".localized)
                    }
                }

                if availableHeight >= 40.0 {
                    NativeMediaProgressBar(
                        progress: displayProgress,
                        color: musicColor,
                        height: 6,
                        isSeekable: state.track.durationSeconds > 0,
                        onScrubChange: { dragging, prog in
                            isScrubbing = dragging
                            scrubbedProgress = prog
                        },
                        onSeek: { newProg in
                            isScrubbing = false
                            store.triggerControlHaptic(.alignment)
                            state.seek(to: newProg, store: store)
                        }
                    )
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            // 2-Row Compact Mode (66pt ~ 144pt inner height): Transport Controls anchored on Row 1
            VStack(spacing: 4) {
                // Row 1: Micro Artwork + Title/Artist + Inline Transport Controls
                HStack(spacing: 6) {
                    Button {
                        activateMusicPlayerApp()
                    } label: {
                        HStack(spacing: 6) {
                            artworkThumbnail(size: 28, cornerRadius: CGFloat(tokens.geometry.controlRadius))

                            VStack(alignment: .leading, spacing: 1) {
                                Text(state.track.title)
                                    .font(tokens.displayFont(size: 11, weight: .bold))
                                    .tracking(tokens.titleTracking)
                                    .foregroundColor(tokens.hudPrimaryInk)
                                    .lineLimit(1)

                                Text(state.track.artist)
                                    .font(tokens.bodyFont(size: 9.0, weight: .medium))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .help("music.activatePlayer".localized)

                    Spacer(minLength: 4)

                    // Micro transport buttons on Row 1 so they are never clipped
                    HStack(spacing: 4) {
                        Button {
                            store.triggerControlHaptic(.alignment)
                            state.previousTrack(store: store)
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("music.previous".localized)
                        .accessibilityLabel("music.previous".localized)

                        Button {
                            store.triggerControlHaptic(.alignment)
                            state.togglePlayPause(store: store)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(musicColor.opacity(0.20))
                                    .frame(width: 26, height: 26)

                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(musicColor)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        }
                        .buttonStyle(HeroPlayPauseButtonStyle())
                        .help("music.playPause".localized)
                        .accessibilityLabel("music.playPause".localized)

                        Button {
                            store.triggerControlHaptic(.alignment)
                            state.nextTrack(store: store)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("music.next".localized)
                        .accessibilityLabel("music.next".localized)
                    }
                }

                // Live 1-line Synced Lyric Preview when space permits (>= 90pt inner height)
                let effectiveLyricsSec = max(0.0, displaySec + state.track.lyricsOffsetSeconds)
                if !state.track.isLyricsHidden,
                   availableHeight >= 90.0,
                   let rawLyrics = state.track.syncedLyrics ?? state.track.lyrics,
                   !rawLyrics.isEmpty,
                   let activeLine = LyricsDisplayView.activeLyricLine(in: rawLyrics, at: effectiveLyricsSec) {
                    HStack(spacing: 4) {
                        Image(systemName: "quote.opening")
                            .font(.system(size: 7.0, weight: .bold))
                            .foregroundColor(musicColor.opacity(0.85))
                        Text(activeLine)
                            .font(tokens.bodyFont(size: 9.5, weight: .bold))
                            .foregroundColor(musicColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(musicColor.opacity(0.10))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                }

                // Row 2: Scrubber + Time
                HStack(spacing: 6) {
                    NativeMediaProgressBar(
                        progress: displayProgress,
                        color: musicColor,
                        height: 12,
                        isSeekable: state.track.durationSeconds > 0,
                        onScrubChange: { dragging, prog in
                            isScrubbing = dragging
                            scrubbedProgress = prog
                        },
                        onSeek: { newProg in
                            isScrubbing = false
                            store.triggerControlHaptic(.alignment)
                            state.seek(to: newProg, store: store)
                        }
                    )

                    if state.track.durationSeconds > 0 {
                        Text("\(timeString(for: displaySec))/\(timeString(for: state.track.durationSeconds))")
                            .purahCaption(size: 8, weight: .medium, design: .monospaced)
                            .monospacedDigit()
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                    } else {
                        Text(UtilityPodCopy.text("music.liveStream", "LIVE"))
                            .purahBadge(size: 7.5, weight: .bold)
                            .foregroundColor(musicColor)
                    }
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    // MARK: - Tier 2: Classic Studio Layout (145pt ~ 214pt)
    @ViewBuilder
    private func classicStudioView(displayProgress: Double, displaySec: Double, isPlaying: Bool, availableHeight: CGFloat = 180.0) -> some View {
        let rawLyrics = state.track.syncedLyrics ?? state.track.lyrics
        let hasLyrics = (rawLyrics != nil && !rawLyrics!.isEmpty)

        VStack(spacing: 6) {
            // Row 1: Artwork + Title/Artist + Lyrics Menu
            HStack(spacing: 10) {
                Button {
                    activateMusicPlayerApp()
                } label: {
                    HStack(spacing: 10) {
                        artworkThumbnail(size: 38, cornerRadius: CGFloat(tokens.geometry.cardRadius))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.track.title)
                                .font(tokens.displayFont(size: 12, weight: .bold))
                                .tracking(tokens.titleTracking)
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)

                            Text(state.track.artist)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .help("music.activatePlayer".localized)

                Spacer(minLength: 4)

                lyricsMenu(hasLyrics: hasLyrics)
            }
            .zIndex(10)

            // Live 1-line Synced Lyric Bar (when lyrics are available in Standard mode)
            let effectiveLyricsSec = max(0.0, displaySec + state.track.lyricsOffsetSeconds)
            if !state.track.isLyricsHidden,
               let rawLyrics,
               !rawLyrics.isEmpty,
               let activeLine = LyricsDisplayView.activeLyricLine(in: rawLyrics, at: effectiveLyricsSec) {
                HStack(spacing: 5) {
                    Image(systemName: "quote.opening")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundColor(musicColor.opacity(0.85))
                    Text(activeLine)
                        .font(tokens.bodyFont(size: 10.5, weight: .bold))
                        .foregroundColor(musicColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(musicColor.opacity(0.10))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                .transition(.opacity)
            }

            // Row 2: Standard Progress Bar + Dual Time Labels
            VStack(spacing: 3) {
                NativeMediaProgressBar(
                    progress: displayProgress,
                    color: musicColor,
                    height: 14,
                    isSeekable: state.track.durationSeconds > 0,
                    onScrubChange: { dragging, prog in
                        isScrubbing = dragging
                        scrubbedProgress = prog
                    },
                    onSeek: { newProg in
                        isScrubbing = false
                        store.triggerControlHaptic(.alignment)
                        state.seek(to: newProg, store: store)
                    }
                )

                HStack {
                    Text(timeString(for: displaySec))
                        .purahCaption(size: 8.5, weight: .medium, design: .monospaced)
                        .monospacedDigit()
                        .foregroundColor(tokens.hudSecondaryInk)
                    Spacer()
                    trailingDurationLabel(displaySec: displaySec)
                }
            }
            .padding(.horizontal, 2)

            // Row 3: Standard Transport Controls
            HStack(spacing: 26) {
                Button {
                    store.triggerControlHaptic(.alignment)
                    state.previousTrack(store: store)
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .frame(width: 30, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(isBackwardHovered ? tokens.hudPrimaryInk.opacity(0.10) : Color.clear)
                        )
                }
                .buttonStyle(MediaNudgeButtonStyle(nudgeOffset: -4))
                .help("music.previous".localized)
                .accessibilityLabel("music.previous".localized)
                .onHover { isBackwardHovered = $0 }

                Button {
                    store.triggerControlHaptic(.alignment)
                    state.togglePlayPause(store: store)
                } label: {
                    ZStack {
                        Circle()
                            .fill(musicColor.opacity(0.20))
                            .frame(width: 32, height: 32)
                            .modifier(OptionalGlow(color: musicColor, enabled: palette.useGlow))

                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(musicColor)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(HeroPlayPauseButtonStyle())
                .help("music.playPause".localized)
                .accessibilityLabel("music.playPause".localized)

                Button {
                    store.triggerControlHaptic(.alignment)
                    state.nextTrack(store: store)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .frame(width: 30, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(isForwardHovered ? tokens.hudPrimaryInk.opacity(0.10) : Color.clear)
                        )
                }
                .buttonStyle(MediaNudgeButtonStyle(nudgeOffset: 4))
                .help("music.next".localized)
                .accessibilityLabel("music.next".localized)
                .onHover { isForwardHovered = $0 }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: - Tier 3: Immersive Vinyl Showcase Layout (>= 215pt)
    @ViewBuilder
    private func immersiveVinylView(displayProgress: Double, displaySec: Double, isPlaying: Bool, availableHeight: CGFloat) -> some View {
        let dynamicArtSize = min(max((availableHeight - 150) * 0.50, 56.0), 160.0)
        let effectiveLyricsSec = max(0.0, displaySec + state.track.lyricsOffsetSeconds)
        let rawLyrics = state.track.syncedLyrics ?? state.track.lyrics
        let hasLyrics = (rawLyrics != nil && !rawLyrics!.isEmpty)
        let showsLyrics = hasLyrics && !state.track.isLyricsHidden

        VStack(spacing: 6) {
            if showsLyrics, let lyrics = rawLyrics {
                // Direct Lyrics Showcase: Compact Track Bar + Flowing Lyrics Sheet
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            activateMusicPlayerApp()
                        } label: {
                            HStack(spacing: 8) {
                                artworkThumbnail(size: 32, cornerRadius: CGFloat(tokens.geometry.controlRadius))

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(state.track.title)
                                        .font(tokens.displayFont(size: 11.5, weight: .bold))
                                        .tracking(tokens.titleTracking)
                                        .foregroundColor(tokens.hudPrimaryInk)
                                        .lineLimit(1)

                                    Text(state.track.artist)
                                        .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                        .help("music.activatePlayer".localized)

                        Spacer()

                        lyricsMenu(hasLyrics: true)
                    }
                    .padding(.horizontal, 2)
                    // The lyrics menu overlays the artwork and title below it.
                    // Without a z-index the later siblings paint over the menu.
                    .zIndex(10)

                    let lyricsText = state.track.syncedLyrics ?? state.track.lyrics ?? lyrics
                    let lyricsAreSynced = state.track.syncedLyrics != nil || MusicLyricSeekMath.hasTimestamps(in: lyricsText)
                    LyricsDisplayView(
                        rawLyrics: lyricsText,
                        currentTime: effectiveLyricsSec,
                        duration: max(state.track.durationSeconds, 1.0),
                        isPlaying: isPlaying,
                        accentColor: musicColor,
                        palette: palette,
                        maxHeight: max(availableHeight - 135, 68),
                        lyricsOffsetSeconds: state.track.lyricsOffsetSeconds,
                        isSynced: lyricsAreSynced,
                        onSeek: { targetProg in
                            store.triggerControlHaptic(.alignment)
                            state.seek(to: targetProg, store: store)
                        }
                    )
                }
                .transition(.opacity)
            } else {
                // Center Artwork & Ambient Glow Showcase
                VStack(spacing: 4) {
                    HStack {
                        Spacer()
                        lyricsMenu(hasLyrics: hasLyrics)
                    }
                    .padding(.horizontal, 4)
                    .zIndex(10)

                    Button {
                        activateMusicPlayerApp()
                    } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                // Ambient dynamic radial glow
                                Circle()
                                    .fill(musicColor.opacity(isPlaying ? 0.32 : 0.12))
                                    .frame(width: dynamicArtSize + 8, height: dynamicArtSize + 8)
                                    .blur(radius: 12)

                                artworkThumbnail(size: dynamicArtSize, cornerRadius: CGFloat(tokens.geometry.cardRadius))
                            }

                            VStack(spacing: 2) {
                                Text(state.track.title)
                                    .font(tokens.displayFont(size: 13, weight: .bold))
                                    .tracking(tokens.titleTracking)
                                    .foregroundColor(tokens.hudPrimaryInk)
                                    .lineLimit(1)

                                Text(state.track.artist)
                                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .help("music.activatePlayer".localized)
                }
                .transition(.opacity)
            }

            Spacer(minLength: 2)

            // High-density Progress Bar
            VStack(spacing: 5) {
                NativeMediaProgressBar(
                    progress: displayProgress,
                    color: musicColor,
                    height: 16,
                    isSeekable: state.track.durationSeconds > 0,
                    onScrubChange: { dragging, prog in
                        isScrubbing = dragging
                        scrubbedProgress = prog
                    },
                    onSeek: { newProg in
                        isScrubbing = false
                        store.triggerControlHaptic(.alignment)
                        state.seek(to: newProg, store: store)
                    }
                )

                HStack {
                    Text(timeString(for: displaySec))
                        .purahCaption(size: 8.5, weight: .medium, design: .monospaced)
                        .monospacedDigit()
                        .foregroundColor(tokens.hudSecondaryInk)
                    Spacer()
                    trailingDurationLabel(displaySec: displaySec)
                }
            }
            .padding(.horizontal, 2)

            // Prominent Transport Controls
            HStack(spacing: 32) {
                Button {
                    store.triggerControlHaptic(.alignment)
                    state.previousTrack(store: store)
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .frame(width: 32, height: 28)
                }
                .buttonStyle(MediaNudgeButtonStyle(nudgeOffset: -5))
                .help("music.previous".localized)
                .accessibilityLabel("music.previous".localized)

                Button {
                    store.triggerControlHaptic(.alignment)
                    state.togglePlayPause(store: store)
                } label: {
                    ZStack {
                        Circle()
                            .fill(musicColor.opacity(0.22))
                            .frame(width: 40, height: 40)
                            .modifier(OptionalGlow(color: musicColor, enabled: palette.useGlow))

                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(musicColor)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .frame(width: 40, height: 40)
                }
                .buttonStyle(HeroPlayPauseButtonStyle())
                .help("music.playPause".localized)
                .accessibilityLabel("music.playPause".localized)

                Button {
                    store.triggerControlHaptic(.alignment)
                    state.nextTrack(store: store)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .frame(width: 32, height: 28)
                }
                .buttonStyle(MediaNudgeButtonStyle(nudgeOffset: 5))
                .help("music.next".localized)
                .accessibilityLabel("music.next".localized)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: - In-Drawer Lyrics Control Menu
    @ViewBuilder
    private func lyricsMenu(hasLyrics: Bool) -> some View {
        let helpText = UtilityPodCopy.text("music.lyrics.options", "Lyrics Options & Timing")
        PurahDropdown(
            entries: lyricsEntries(hasLyrics: hasLyrics),
            // Drawer menus expand into the drawer, never into a separate
            // popover window: leaving the drawer's hit region collapses it.
            presentation: .inline(expandsUpward: false, alignTrailing: true),
            panelWidth: 220,
            panelMaxHeight: 300
        ) {
            HStack(spacing: 3) {
                if state.isReloadingLyrics {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.55)
                        .frame(width: 10, height: 10)
                } else {
                    Image(systemName: hasLyrics && !state.track.isLyricsHidden ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 10, weight: .semibold))
                }
                if hasLyrics && !state.track.isLyricsHidden && abs(state.track.lyricsOffsetSeconds) >= 0.05 {
                    Text(String(format: "%+.1fs", state.track.lyricsOffsetSeconds))
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                }
            }
            .foregroundColor(hasLyrics && !state.track.isLyricsHidden ? musicColor : tokens.hudSecondaryInk)
            .padding(.horizontal, 5)
            .padding(.vertical, 2.5)
            .background((hasLyrics && !state.track.isLyricsHidden ? musicColor : tokens.hudPrimaryInk).opacity(0.10))
            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
        }
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private func lyricsEntries(hasLyrics: Bool) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = []

        if hasLyrics && !state.track.lyricsCandidates.isEmpty {
            entries.append(.item(PurahDropdownItem(
                id: "lyrics-versions",
                title: UtilityPodCopy.text("music.lyrics.switchVersion", "Switch Lyrics Version"),
                children: state.track.lyricsCandidates.map { candidate in
                    .item(PurahDropdownItem(
                        id: "lyrics-\(candidate.id)",
                        title: candidate.displayLabel,
                        isSelected: candidate.id == state.track.selectedLyricsCandidateId,
                        action: { state.selectLyricsCandidate(candidate, store: store) }
                    ))
                }
            )))
            entries.append(.separator("lyrics-versions-end"))
        }

        if hasLyrics {
            entries.append(.item(PurahDropdownItem(
                id: "lyrics-earlier",
                title: UtilityPodCopy.text("music.lyrics.earlier", "Timing: Earlier (-0.5s)"),
                action: { state.adjustLyricsOffset(by: -0.5, store: store) }
            )))
            entries.append(.item(PurahDropdownItem(
                id: "lyrics-later",
                title: UtilityPodCopy.text("music.lyrics.later", "Timing: Later (+0.5s)"),
                action: { state.adjustLyricsOffset(by: 0.5, store: store) }
            )))
            if abs(state.track.lyricsOffsetSeconds) >= 0.05 {
                let formattedOffset = String(format: "%+.1fs", state.track.lyricsOffsetSeconds)
                entries.append(.item(PurahDropdownItem(
                    id: "lyrics-reset-timing",
                    title: UtilityPodCopy.format("music.lyrics.resetTiming", "Reset Timing (%@)", formattedOffset),
                    action: { state.resetLyricsOffset(store: store) }
                )))
            }
            entries.append(.separator("lyrics-timing-end"))
        }

        if state.track.isLyricsHidden {
            entries.append(.item(PurahDropdownItem(
                id: "lyrics-show",
                title: UtilityPodCopy.text("music.lyrics.show", "Show Lyrics"),
                action: { state.setLyricsHidden(false, store: store) }
            )))
        } else if hasLyrics {
            entries.append(.item(PurahDropdownItem(
                id: "lyrics-hide",
                title: UtilityPodCopy.text("music.lyrics.hide", "Hide Lyrics for This Track"),
                action: { state.setLyricsHidden(true, store: store) }
            )))
        }
        entries.append(.item(PurahDropdownItem(
            id: "lyrics-refetch",
            title: UtilityPodCopy.text("music.lyrics.refetch", "Re-fetch Lyrics"),
            isDisabled: state.isReloadingLyrics,
            action: { state.reloadLyrics(store: store) }
        )))
        return entries
    }

    @ViewBuilder
    private func trailingDurationLabel(displaySec: Double) -> some View {
        if state.track.durationSeconds > 0 {
            Button {
                showsRemainingTime.toggle()
                store.triggerControlHaptic(.alignment)
            } label: {
                Text(
                    MusicLyricSeekMath.formatTime(
                        currentSeconds: showsRemainingTime ? displaySec : state.track.durationSeconds,
                        totalDuration: state.track.durationSeconds,
                        showRemaining: showsRemainingTime
                    )
                )
                .purahCaption(size: 8.5, weight: .medium, design: .monospaced)
                .monospacedDigit()
                .foregroundColor(tokens.hudSecondaryInk)
            }
            .buttonStyle(.plain)
            .help(UtilityPodCopy.text("music.toggleRemainingTime", "Click to toggle remaining / total time"))
            .accessibilityLabel(UtilityPodCopy.text("music.toggleRemainingTime", "Click to toggle remaining / total time"))
        } else {
            Text(UtilityPodCopy.text("music.liveStream", "LIVE"))
                .purahBadge(size: 7.5, weight: .bold)
                .foregroundColor(musicColor)
        }
    }

    // MARK: - Reusable Artwork Thumbnail
    @ViewBuilder
    private func artworkThumbnail(size: CGFloat, cornerRadius: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let data = state.track.artworkData, let nsImg = MusicArtworkImageCache.image(for: data) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1.0)
                    )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(musicColor.opacity(0.15))
                        .frame(width: size, height: size)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .stroke(musicColor.opacity(0.7), lineWidth: 1.2)
                        )
                        .modifier(OptionalGlow(color: musicColor, enabled: palette.useGlow))

                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundColor(musicColor)
                        .symbolEffect(.bounce, value: state.isPlaying)
                }
            }

            // Audio Source Badge
            let badgeSize: CGFloat = max(size * 0.34, 14.0)
            if let appIcon = Self.resolveSourceAppIcon(sourceApp: state.track.sourceApp, bundleId: state.track.sourceBundleId) {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: badgeSize, height: badgeSize)
                    .shadow(color: tokens.contactShadow, radius: 2, x: 0, y: 1)
                    .offset(x: 3, y: 3)
            } else {
                ZStack {
                    Circle()
                        .fill(sourceBadgeColor(for: state.track.sourceApp, bundleId: state.track.sourceBundleId))
                        .frame(width: badgeSize, height: badgeSize)
                        .overlay(
                            Circle().stroke(tokens.innerSpecularBorder, lineWidth: 0.5)
                        )
                        .shadow(color: tokens.contactShadow, radius: 2, x: 0, y: 1)

                    Image(systemName: sourceIconName(for: state.track.sourceApp))
                        .font(.system(size: badgeSize * 0.55, weight: .bold))
                        .foregroundColor(sourceBadgeColor(for: state.track.sourceApp, bundleId: state.track.sourceBundleId).highContrastInk)
                }
                .offset(x: 3, y: 3)
            }
        }
    }

    @MainActor
    private static var sourceAppIconCache: [String: NSImage] = [:]

    @MainActor
    public static func resolveSourceAppIcon(sourceApp: String, bundleId: String) -> NSImage? {
        let cacheKey = "\(sourceApp.lowercased())|\(bundleId)"
        if let cached = sourceAppIconCache[cacheKey] {
            return cached
        }

        var candidateBundleIds: [String] = []
        if !bundleId.isEmpty {
            candidateBundleIds.append(bundleId)
        }
        if let knownId = SystemMusicSyncService.knownBundleId(forSourceApp: sourceApp),
           !candidateBundleIds.contains(knownId) {
            candidateBundleIds.append(knownId)
        }

        let lower = sourceApp.lowercased()
        if lower == "music" || lower == "apple music" {
            candidateBundleIds.append("com.apple.Music")
        } else if lower.contains("spotify") {
            candidateBundleIds.append("com.spotify.client")
        } else if lower.contains("chrome") || lower == "google chrome" {
            candidateBundleIds.append("com.google.Chrome")
        } else if lower.contains("safari") {
            candidateBundleIds.append("com.apple.Safari")
        } else if lower == "arc" || lower.contains("arc") {
            candidateBundleIds.append("company.thebrowser.Browser")
        } else if lower.contains("netease") {
            candidateBundleIds.append("com.netease.163music")
        } else if lower.contains("qqmusic") || lower.contains("qq music") {
            candidateBundleIds.append("com.tencent.QQMusicMac")
        }

        for targetBundleId in candidateBundleIds {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: targetBundleId) {
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                sourceAppIconCache[cacheKey] = icon
                return icon
            }
            if let runningIcon = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleId).first?.icon {
                sourceAppIconCache[cacheKey] = runningIcon
                return runningIcon
            }
            if targetBundleId == "com.apple.Music",
               FileManager.default.fileExists(atPath: "/System/Applications/Music.app") {
                let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Music.app")
                sourceAppIconCache[cacheKey] = icon
                return icon
            }
            if targetBundleId == "com.apple.Safari" {
                let safariPaths = [
                    "/Applications/Safari.app",
                    "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                    "/System/Applications/Safari.app"
                ]
                for path in safariPaths where FileManager.default.fileExists(atPath: path) {
                    let icon = NSWorkspace.shared.icon(forFile: path)
                    sourceAppIconCache[cacheKey] = icon
                    return icon
                }
            }
        }

        return nil
    }

    private func sourceBadgeColor(for source: String, bundleId: String) -> Color {
        let lower = source.lowercased()
        if lower.contains("spotify") || bundleId == "com.spotify.client" {
            return Color(hex: "#1DB954")
        } else if lower.contains("chrome") || lower.contains("safari") || lower.contains("browser") || bundleId == "com.google.Chrome" || bundleId == "com.apple.Safari" {
            return Color(hex: "#4285F4")
        } else {
            return Color(hex: "#FA2D48")
        }
    }

    private func sourceIconName(for source: String) -> String {
        let lower = source.lowercased()
        if lower.contains("spotify") {
            return "waveform"
        } else if lower.contains("chrome") || lower.contains("safari") || lower.contains("browser") {
            return "globe"
        } else {
            return "music.note"
        }
    }

    private func activateMusicPlayerApp() {
        store.triggerControlHaptic(.levelChange)
        state.activateSourcePlayer(store: store)
    }

    private func timeString(for seconds: Double) -> String {
        MusicLyricSeekMath.formatTime(currentSeconds: seconds, totalDuration: state.track.durationSeconds)
    }
}

/// Bounded 2-entry decoded artwork cache so the 0.5 s playback TimelineView
/// never re-decodes compressed JPEG/PNG album art on the main actor every tick.
@MainActor
enum MusicArtworkImageCache {
    private struct Key: Equatable {
        let count: Int
        let prefix: Data
        let suffix: Data
    }

    private static var entries: [(key: Key, image: NSImage)] = []

    static func image(for data: Data) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let key = Key(
            count: data.count,
            prefix: Data(data.prefix(32)),
            suffix: Data(data.suffix(32))
        )
        if let hit = entries.first(where: { $0.key == key }) {
            return hit.image
        }
        guard let decoded = NSImage(data: data) else { return nil }
        entries.insert((key, decoded), at: 0)
        if entries.count > 2 {
            entries.removeLast(entries.count - 2)
        }
        return decoded
    }

    static func clear() {
        entries.removeAll()
    }
}

// MARK: - Reactive Tactile Button Styles for Media Controls
public struct MediaNudgeButtonStyle: ButtonStyle {
    public let nudgeOffset: CGFloat

    public init(nudgeOffset: CGFloat) {
        self.nudgeOffset = nudgeOffset
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .offset(x: configuration.isPressed ? nudgeOffset : 0)
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(PurahMotionPolicy.press, value: configuration.isPressed)
    }
}

public struct HeroPlayPauseButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .animation(PurahMotionPolicy.press, value: configuration.isPressed)
    }
}

// MARK: - Native Tactile Media Progress Bar (Standard Clean Scrubber)
public struct NativeMediaProgressBar: View {
    public let progress: Double
    public let color: Color
    public var height: CGFloat = 16
    public var isSeekable: Bool = true
    public let onScrubChange: (Bool, Double) -> Void
    public let onSeek: (Double) -> Void

    @State private var isHovered: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var dragProgress: Double = 0.0
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        progress: Double,
        color: Color,
        height: CGFloat = 16,
        isSeekable: Bool = true,
        onScrubChange: @escaping (Bool, Double) -> Void,
        onSeek: @escaping (Double) -> Void
    ) {
        self.progress = progress
        self.color = color
        self.height = height
        self.isSeekable = isSeekable
        self.onScrubChange = onScrubChange
        self.onSeek = onSeek
    }

    public var body: some View {
        GeometryReader { geo in
            let totalW = geo.size.width
            let activeProg = isSeekable ? min(max(isScrubbing ? dragProgress : progress, 0.0), 1.0) : 1.0
            let fillW = totalW * CGFloat(activeProg)
            let trackHeight: CGFloat = (isSeekable && (isHovered || isScrubbing)) ? 5.5 : 3.5
            let thumbDiameter: CGFloat = (isSeekable && (isHovered || isScrubbing)) ? 10.0 : 0.0

            ZStack(alignment: .leading) {
                // Background Track
                Capsule()
                    .fill(tokens.recessedWellFill)
                    .frame(width: totalW, height: trackHeight)

                // Elapsed Progress Fill
                Capsule()
                    .fill(color.opacity(isSeekable ? 1.0 : 0.45))
                    .frame(width: max(fillW, 0.0), height: trackHeight)

                // Playhead Thumb (Expands smoothly on hover/scrub)
                if isSeekable && (isHovered || isScrubbing) {
                    Circle()
                        .fill(tokens.hudPrimaryInk)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .shadow(color: tokens.contactShadow, radius: 2, x: 0, y: 1)
                        .offset(x: min(max(fillW - thumbDiameter / 2.0, 0), max(totalW - thumbDiameter, 0)))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: totalW, height: geo.size.height, alignment: .center)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard isSeekable else { return }
                withAnimation(PurahMotionPolicy.hover) {
                    isHovered = hovering
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isSeekable else { return }
                        isScrubbing = true
                        let p = min(max(value.location.x / max(totalW, 1.0), 0.0), 1.0)
                        dragProgress = p
                        onScrubChange(true, p)
                    }
                    .onEnded { value in
                        guard isSeekable else { return }
                        let final = min(max(value.location.x / max(totalW, 1.0), 0.0), 1.0)
                        isScrubbing = false
                        onScrubChange(false, final)
                        onSeek(final)
                    }
            )
            // A pointer-drag-only control has no keyboard path; VoiceOver's
            // adjustable action is the equivalent, in 2% steps.
            .accessibilityElement()
            .accessibilityLabel("music.progress".localized)
            .accessibilityValue(isSeekable ? "\(Int(progress * 100))%" : UtilityPodCopy.text("music.liveStream", "LIVE"))
            .accessibilityAdjustableAction { direction in
                guard isSeekable else { return }
                switch direction {
                case .increment:
                    onSeek(min(progress + 0.02, 1.0))
                case .decrement:
                    onSeek(max(progress - 0.02, 0.0))
                @unknown default:
                    break
                }
            }
        }
        .frame(height: height)
    }
}

// MARK: - Backward-Compatible Scrubber Wrapper
public struct FluidWaveformScrubber: View {
    public let progress: Double
    public let isPlaying: Bool
    public let color: Color
    public let samples: [Double]
    public var barCount: Int = 30
    public var waveformHeight: CGFloat = 20
    public let onScrubChange: (Bool, Double) -> Void
    public let onSeek: (Double) -> Void

    public init(
        progress: Double,
        isPlaying: Bool,
        color: Color,
        samples: [Double] = [],
        barCount: Int = 30,
        waveformHeight: CGFloat = 20,
        onScrubChange: @escaping (Bool, Double) -> Void,
        onSeek: @escaping (Double) -> Void
    ) {
        self.progress = progress
        self.isPlaying = isPlaying
        self.color = color
        self.samples = samples
        self.barCount = barCount
        self.waveformHeight = waveformHeight
        self.onScrubChange = onScrubChange
        self.onSeek = onSeek
    }

    public var body: some View {
        NativeMediaProgressBar(
            progress: progress,
            color: color,
            height: waveformHeight,
            onScrubChange: onScrubChange,
            onSeek: onSeek
        )
    }
}

// MARK: - Native Flowing Time-Synced Lyrics View (Apple Music Style Auto-Scroll)
public struct LyricsDisplayView: View {
    public let rawLyrics: String
    public let currentTime: Double
    public let duration: Double
    public let isPlaying: Bool
    public let accentColor: Color
    public let palette: ThemePalette
    public let maxHeight: CGFloat
    public var lyricsOffsetSeconds: Double = 0.0
    public var isSynced: Bool = true
    public let onSeek: (Double) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var parsedLines: [ParsedLyricLine] {
        Self.parseLyrics(rawLyrics)
    }

    private var activeLineIndex: Int {
        guard !parsedLines.isEmpty else { return 0 }
        var active = 0
        for (idx, line) in parsedLines.enumerated() {
            if line.time <= currentTime + 0.25 {
                active = idx
            } else {
                break
            }
        }
        return active
    }

    public init(
        rawLyrics: String,
        currentTime: Double = 0.0,
        duration: Double = 1.0,
        isPlaying: Bool = true,
        accentColor: Color,
        palette: ThemePalette,
        maxHeight: CGFloat,
        lyricsOffsetSeconds: Double = 0.0,
        isSynced: Bool = true,
        onSeek: @escaping (Double) -> Void = { _ in }
    ) {
        self.rawLyrics = rawLyrics
        self.currentTime = currentTime
        self.duration = duration
        self.isPlaying = isPlaying
        self.accentColor = accentColor
        self.palette = palette
        self.maxHeight = maxHeight
        self.lyricsOffsetSeconds = lyricsOffsetSeconds
        self.isSynced = isSynced
        self.onSeek = onSeek
    }

    public var body: some View {
        let lines = parsedLines

        ScrollViewReader { proxy in
            PurahScrollableBody {
                VStack(alignment: .leading, spacing: 10) {
                    // Top breathing room
                    Spacer().frame(height: 12)

                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        let isCurrent = isSynced && (index == activeLineIndex)

                        Button {
                            if let targetProg = MusicLyricSeekMath.targetProgress(
                                lineTime: line.time,
                                lyricsOffsetSeconds: lyricsOffsetSeconds,
                                durationSeconds: duration,
                                isSynced: isSynced
                            ) {
                                onSeek(targetProg)
                            }
                        } label: {
                            Text(line.text)
                                .font(tokens.displayFont(size: isCurrent ? 13.5 : 11.5, weight: isCurrent ? .bold : .medium))
                                .tracking(tokens.titleTracking)
                                .foregroundColor(isCurrent ? tokens.hudPrimaryInk : tokens.hudPrimaryInk.opacity(isSynced ? 0.35 : 0.78))
                                .lineSpacing(2)
                                .scaleEffect(isCurrent ? 1.03 : 1.0, anchor: .leading)
                                .shadow(color: isCurrent ? accentColor.opacity(0.55) : .clear, radius: 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    }

                    // Bottom breathing room
                    Spacer().frame(height: 18)
                }
                .padding(.horizontal, 6)
            }
            .frame(maxHeight: maxHeight)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.12),
                        .init(color: .black, location: 0.88),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onChange(of: activeLineIndex) { _, newIndex in
                guard isSynced, lines.indices.contains(newIndex) else { return }
                if reduceMotion {
                    proxy.scrollTo(lines[newIndex].id, anchor: .center)
                } else {
                    withAnimation(PurahMotionPolicy.surface) {
                        proxy.scrollTo(lines[newIndex].id, anchor: .center)
                    }
                }
            }
            .onAppear {
                if isSynced, lines.indices.contains(activeLineIndex) {
                    proxy.scrollTo(lines[activeLineIndex].id, anchor: .center)
                }
            }
        }
    }

    public static func parseLyrics(_ raw: String) -> [ParsedLyricLine] {
        LRCParser.parse(raw)
    }

    public static func activeLyricLine(in raw: String, at currentTime: Double) -> String? {
        LRCParser.activeLine(in: raw, at: currentTime)
    }
}

public struct AudioOutputDevicePickerView: View {
    public let accentColor: Color
    @ObservedObject private var deviceManager = AudioOutputDeviceManager.shared

    public init(accentColor: Color) {
        self.accentColor = accentColor
    }

    public var body: some View {
        PurahDropdown(
            entries: deviceManager.outputDevices.map { device in
                .item(PurahDropdownItem(
                    id: String(device.id),
                    title: device.name,
                    systemImage: device.systemIcon,
                    isSelected: device.id == deviceManager.defaultOutputDeviceId,
                    action: { _ = deviceManager.selectOutputDevice(id: device.id) }
                ))
            } + [
                .separator("devices"),
                .item(PurahDropdownItem(
                    id: "refresh",
                    title: UtilityPodCopy.text("music.audio.refreshDevices", "Refresh Audio Devices"),
                    systemImage: "arrow.clockwise",
                    showsCheckmark: false,
                    action: { deviceManager.refreshDevices() }
                ))
            ],
            presentation: .inline(),
            panelWidth: 210,
            panelMaxHeight: 220
        ) {
            let current = deviceManager.activeDevice
            PurahHeaderMenuLabel(
                text: shortDeviceLabel(for: current?.name ?? "Output"),
                icon: current?.systemIcon ?? "speaker.wave.2.fill",
                tint: accentColor,
                maxTextWidth: 96
            )
        }
        .fixedSize()
        .help("help.switchAudioOutput".localized)
        .accessibilityLabel("help.switchAudioOutput".localized)
        .onAppear {
            deviceManager.refreshDevices()
        }
    }

    private func shortDeviceLabel(for name: String) -> String {
        if name.count <= 12 { return name }
        if name.lowercased().contains("airpods") { return "AirPods" }
        if name.lowercased().contains("speaker") { return "Speakers" }
        if name.lowercased().contains("headphone") { return "Headphones" }
        return String(name.prefix(10)) + "…"
    }
}
