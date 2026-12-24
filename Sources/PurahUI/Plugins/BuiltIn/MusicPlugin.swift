import SwiftUI
import AppKit
import PurahCore
import UniformTypeIdentifiers

// MARK: - Music Plugin
public struct MusicPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "music",
        displayName: "Music",
        systemIcon: "music.note",
        author: "Project Purah",
        version: "0.1.0",
        description: "System media control and playback monitor",
        defaultEdge: .right,
        preferredZone: .goldenAction,
        ergonomicWeight: 25.0,
        minLengthRatio: 0.14,
        defaultColorHex: "#FF375F",
        permissions: [.appleMusic]
    )

    public let state: MusicPluginState

    public init(state: MusicPluginState = MusicPluginState()) {
        self.state = state
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        let storeTrack = context.store._musicTrack
        let liveTrack = storeTrack.isPlaying ? storeTrack : (!storeTrack.title.isEmpty ? storeTrack : state.track)
        let hasTrack = !liveTrack.title.isEmpty
        let isPlaying = hasTrack
            && (storeTrack.isPlaying || state.isPlaying || (state.currentAudioLevel > 0.008))
        state.syncAudioLatencyOffset()

        return .audioWave(
            style: state.railStyle,
            subStyle: state.dynamicSubStyle,
            track: liveTrack,
            progress: liveTrack.calculatedProgress,
            samples: hasTrack ? liveTrack.waveformSamples : [],
            isPlaying: isPlaying,
            isAnimated: hasTrack && state.isWaveformAnimationEnabled
        )
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(MusicDrawerView(state: state, store: context.store))
    }

    public static func normalizedSourceDisplayName(sourceApp: String, bundleId: String = "") -> String {
        let lower = sourceApp.lowercased()
        if lower == "music" || lower == "apple music" || bundleId == "com.apple.Music" {
            return "Apple Music"
        }
        if lower.contains("spotify") || bundleId == "com.spotify.client" {
            return "Spotify"
        }
        if lower.contains("chrome") {
            return "Chrome"
        }
        if lower.contains("safari") {
            return "Safari"
        }
        if (sourceApp.isEmpty || sourceApp == "Media Player"), !bundleId.isEmpty {
            if let known = SystemMusicSyncService.knownDisplayName(for: bundleId) {
                return known
            }
            if let installed = SystemMusicSyncService.installedAppDisplayName(forBundleIdentifier: bundleId) {
                return installed
            }
        }
        return sourceApp
    }

    public func headerAccessory(context: PurahPluginContext) -> PurahHeaderAccessoryDescriptor? {
        let hasTrack = !state.track.title.isEmpty || !context.store._musicTrack.title.isEmpty
        guard hasTrack else { return nil }
        let source = (!state.track.sourceApp.isEmpty && state.track.sourceApp != "Media Player")
            ? state.track.sourceApp
            : context.store._musicTrack.sourceApp
        let bundleId = !state.track.sourceBundleId.isEmpty
            ? state.track.sourceBundleId
            : context.store._musicTrack.sourceBundleId
        let displaySource = Self.normalizedSourceDisplayName(sourceApp: source, bundleId: bundleId)
        guard !displaySource.isEmpty else { return nil }
        return .badge(displaySource)
    }

    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        AnyView(AudioOutputDevicePickerView(accentColor: context.accentColor))
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(MusicPluginSettingsView(state: state, store: store))
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 110.0 }
    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 295.0 }
    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 360.0 }
    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 300.0, maximum: 480.0)
    }

    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        context.performHaptic(.alignment)
        state.togglePlayPause(store: context.store)
    }

    /// Builds a clean Now Playing text handoff payload for sharing a track with
    /// AI, Notes, Clipboard, or Todos.
    public static func handoffPayload(for track: MusicTrackInfo) -> PurahHandoffPayload? {
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = normalizedSourceDisplayName(sourceApp: track.sourceApp, bundleId: track.sourceBundleId)

        var lines: [String] = []
        if !artist.isEmpty {
            lines.append("\(title) — \(artist)")
        } else {
            lines.append(title)
        }
        if !album.isEmpty {
            lines.append("Album: \(album)")
        }
        if !source.isEmpty && source != "Media Player" {
            lines.append("Player: \(source)")
        }
        return PurahHandoffPayload(
            kind: .text,
            text: lines.joined(separator: "\n"),
            title: title,
            sourcePluginId: "music"
        ).validated()
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let track = !state.track.title.isEmpty ? state.track : store._musicTrack
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = Self.normalizedSourceDisplayName(
            sourceApp: track.sourceApp,
            bundleId: track.sourceBundleId
        )
        let status = track.isPlaying ? "Playing" : "Paused"

        var summary = "\(status): \(title)"
        if !artist.isEmpty {
            summary += " — \(artist)"
        }

        var items: [String] = []
        items.append("Track: \(title)\(artist.isEmpty ? "" : " by \(artist)")")
        if !album.isEmpty {
            items.append("Album: \(album)")
        }
        items.append("State: \(status)")
        if !source.isEmpty && source != "Media Player" {
            items.append("Source App: \(source)")
        }

        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "Music",
            summary: summary,
            items: items
        )
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        [
            PurahAIActionDescriptor(
                actionId: "play_pause",
                podId: manifest.id,
                title: "Play / Pause Music",
                description: "Toggle play/pause on the active system media player",
                parameters: [],
                parametersHint: "{}",
                requiresApproval: false
            ),
            PurahAIActionDescriptor(
                actionId: "next_track",
                podId: manifest.id,
                title: "Next Track",
                description: "Skip to the next track in the active system media player",
                parameters: [],
                parametersHint: "{}",
                requiresApproval: false
            ),
            PurahAIActionDescriptor(
                actionId: "previous_track",
                podId: manifest.id,
                title: "Previous Track",
                description: "Return to the previous track in the active system media player",
                parameters: [],
                parametersHint: "{}",
                requiresApproval: false
            )
        ]
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        switch actionId {
        case "play_pause":
            state.togglePlayPause(store: store)
            let nowPlaying = state.track.isPlaying ? "Playing" : "Paused"
            return .success("Toggled playback (\(nowPlaying)).")
        case "next_track":
            state.nextTrack(store: store)
            return .success("Skipped to next track.")
        case "previous_track":
            state.previousTrack(store: store)
            return .success("Skipped to previous track.")
        default:
            return .failure("Unknown Music action '\(actionId)'.")
        }
    }
}

// MARK: - Calendar Plugin

public struct MusicPluginSettingsView: View {
    public let state: MusicPluginState
    public let store: PurahWorkspaceStore

    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(state: MusicPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "music") as? MusicPlugin)?.state ?? MusicPluginState()
        self.init(state: pluginState, store: store)
    }

    @ViewBuilder
    private func styleTile(title: String, icon: String, style: MusicRailStyle) -> some View {
        let isSelected = state.railStyle == style
        Button {
            withAnimation(PurahMotionPolicy.tabSwitch) {
                state.railStyle = style
                state.save()
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(isSelected ? tokens.primaryAccent : tokens.hudSecondaryInk)

                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium, design: .rounded))
                    .foregroundColor(isSelected ? tokens.primaryAccent : tokens.hudPrimaryInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                    .fill(isSelected ? tokens.primaryAccent.opacity(0.12) : tokens.controlFill.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                    .stroke(isSelected ? tokens.primaryAccent : tokens.cardBorder, lineWidth: isSelected ? 1.4 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Card 1: Rail Bar Visualizer Style
            PurahPluginSettingsCard(
                title: "Rail Bar Visualizer Style",
                subtitle: "Choose bezel visualization and rendering style",
                icon: "waveform",
                iconColor: tokens.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        styleTile(title: "Minimalist Pod", icon: "capsule.portrait.fill", style: .minimalist)
                        styleTile(title: "Smooth Progress", icon: "chart.bar.fill", style: .smoothProgress)
                        styleTile(title: "Dynamic Wave", icon: "waveform.path.ecg", style: .dynamicWaveform)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 10))
                            .foregroundColor(tokens.primaryAccent)
                        Text(styleDescription(for: state.railStyle))
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tokens.recessedWellFill.opacity(0.55))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(tokens.cardBorder, lineWidth: 0.8)
                    )
                }
            }

            // Card 2: Dynamic Rhythm & Latency Calibration (only when dynamicWaveform)
            if state.railStyle == .dynamicWaveform {
                PurahPluginSettingsCard(
                    title: "Dynamic Rhythm & Latency Calibration",
                    subtitle: "Fine-tune audio wave responsiveness and visualizer scheme",
                    icon: "sparkles",
                    iconColor: palette.secondaryAccent
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("music.effectScheme".localized)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                Spacer()
                                Text(state.dynamicSubStyle.displayName)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(tokens.primaryAccent)
                            }

                            HStack(spacing: 6) {
                                ForEach(DynamicWaveformSubStyle.allCases, id: \.self) { sub in
                                    let isSelected = state.dynamicSubStyle == sub
                                    Button {
                                        withAnimation(PurahMotionPolicy.tabSwitch) {
                                            state.dynamicSubStyle = sub
                                            state.save()
                                        }
                                    } label: {
                                        Text(sub.displayName)
                                            .font(.system(size: 10, weight: isSelected ? .bold : .medium, design: .rounded))
                                            .foregroundColor(isSelected ? tokens.primaryAccent : tokens.hudPrimaryInk)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                    .fill(isSelected ? tokens.primaryAccent.opacity(0.14) : tokens.controlFill.opacity(0.55))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                    .stroke(isSelected ? tokens.primaryAccent : tokens.cardBorder, lineWidth: isSelected ? 1.2 : 0.6)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            Text(dynamicSubStyleDescription(for: state.dynamicSubStyle))
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }

                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "bolt.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(tokens.warningAccent)
                                .padding(.top, 1)
                            Text("music.dynamicWave.powerNotice".localized)
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tokens.warningAccent.opacity(0.08))
                        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                                .stroke(tokens.warningAccent.opacity(0.24), lineWidth: 0.8)
                        )

                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("music.beatAlignment".localized)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                Spacer()
                                let autoMs = Int(round(SystemAudioLiveMonitor.shared.autoHardwareLatencyMs))
                                Text(
                                    autoMs > 0
                                        ? (state.rhythmOffsetMs <= 0 ? "Auto \(autoMs)ms" : String(format: "Auto %dms + %.0fms", autoMs, state.rhythmOffsetMs))
                                        : (state.rhythmOffsetMs <= 0 ? "0 ms (Auto)" : String(format: "+%.0f ms", state.rhythmOffsetMs))
                                )
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(tokens.primaryAccent)
                            }

                            Slider(value: Binding(
                                get: { max(state.rhythmOffsetMs, 0.0) },
                                set: {
                                    state.rhythmOffsetMs = $0
                                    state.save()
                                    state.syncAudioLatencyOffset($0)
                                }
                            ), in: 0...200, step: 10)
                            .accessibilityLabel("music.beatAlignment".localized)

                            HStack {
                                Text("music.outputSpeakers".localized)
                                    .font(.system(size: 9))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                Spacer()
                                Text("music.outputAirPods".localized)
                                    .font(.system(size: 9))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                        }
                        .padding(9)
                        .background(tokens.recessedWellFill.opacity(0.55))
                        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                                .stroke(tokens.cardBorder, lineWidth: 0.8)
                        )

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("music.rhythmAnimation".localized)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("music.rhythmAnimation.desc".localized)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { state.isWaveformAnimationEnabled },
                                set: {
                                    state.isWaveformAnimationEnabled = $0
                                    state.save()
                                    store.isMusicWaveformAnimationEnabled = $0
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .purahRowAccessibility("music.rhythmAnimation".localized, detail: "music.rhythmAnimation.desc".localized)
                        }
                        .padding(9)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .fill(tokens.controlFill.opacity(0.55))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: 0.8)
                        )
                    }
                }
            }

            // Card 3: Live Audio Source
            PurahPluginSettingsCard(
                title: "Live Audio Source",
                subtitle: "Currently detected system media player",
                icon: "speaker.wave.2.fill",
                iconColor: tokens.successAccent
            ) {
                HStack(spacing: 8) {
                    let currentSource = !store._musicTrack.sourceApp.isEmpty ? store._musicTrack.sourceApp : state.track.sourceApp
                    HStack(spacing: 6) {
                        Image(systemName: "music.note")
                            .font(.system(size: 11))
                            .foregroundColor(tokens.primaryAccent)
                        Text("Player: \(currentSource.isEmpty ? "None" : currentSource)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundColor(tokens.hudPrimaryInk)
                    }

                    Spacer()

                    let isPlaying = store._musicTrack.isPlaying
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isPlaying ? tokens.successAccent : tokens.hudSecondaryInk)
                            .frame(width: 7, height: 7)
                        Text(isPlaying ? "Playing" : "Paused")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundColor(isPlaying ? tokens.successAccent : tokens.hudSecondaryInk)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isPlaying ? tokens.successAccent.opacity(0.1) : tokens.hudPrimaryInk.opacity(0.05))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(isPlaying ? tokens.successAccent.opacity(0.25) : tokens.cardBorder.opacity(0.2), lineWidth: 0.8)
                    )
                }
            }
        }
    }

    private func styleDescription(for style: MusicRailStyle) -> String {
        switch style {
        case .minimalist:
            return "Clean, static ambient capsule with zero animation and zero CPU usage."
        case .smoothProgress:
            return "Silky 60 FPS live-gliding progress bar driven by time-anchor calculation."
        case .dynamicWaveform:
            return "Metal GPU continuous fluid audio wave undulating to the rhythm of playback."
        }
    }

    private func dynamicSubStyleDescription(for sub: DynamicWaveformSubStyle) -> String {
        switch sub {
        case .neonVUTower:
            return "Cyberpunk 12-block multi-color spectrum tower bouncing to live bass kicks and beats."
        case .auroraWave:
            return "Seamless aurora borealis undulating gradient ribbon with organic acoustic breathing."
        }
    }
}

