// Sources/PurahCore/Store/PurahWorkspaceStore+Persistence.swift
import Foundation
import AppKit

// Local persistence: reading and writing the workspace layout.
//
// Split out of `PurahWorkspaceStore` because it is the one part of the store
// with no run-time dependency on layout or UI state — it only serialises and
// deserialises. Keeping it here means a persistence change cannot accidentally
// be reviewed as a layout change.
extension PurahWorkspaceStore {
    // MARK: - Local Persistence
    public static func resetToFactoryDefaults(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: "purah.pods")
    }

    /// Decodes the saved pod list one element at a time.
    ///
    /// Decoding the whole array at once means one renamed raw value or one
    /// missing key fails every entry, and the load then falls back to the
    /// default pods, which the next save writes over the person's layout. An
    /// entry that still decodes is kept; only the broken ones are dropped.
    /// `pods == nil` means nothing at all could be decoded.
    static func decodeSavedPods(from data: Data) -> (pods: [SlotPod]?, droppedCount: Int) {
        if let pods = try? JSONDecoder().decode([SlotPod].self, from: data) {
            return (pods, 0)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let elements = object as? [Any] else {
            return (nil, 0)
        }
        var kept: [SlotPod] = []
        var dropped = 0
        for element in elements {
            guard let elementData = try? JSONSerialization.data(withJSONObject: element),
                  let pod = try? JSONDecoder().decode(SlotPod.self, from: elementData) else {
                dropped += 1
                continue
            }
            kept.append(pod)
        }
        return (kept.isEmpty ? nil : kept, dropped)
    }

    public func loadPersistentState() {
        let defaults = userDefaults
        loadExternalDecomposedState()

        if defaults.data(forKey: "purah.pods") != nil && defaults.object(forKey: "purah.hasCompletedOnboarding") == nil {
            defaults.set(true, forKey: "purah.hasCompletedOnboarding")
        }

        if let data = defaults.data(forKey: "purah.pods") {
            let restored = Self.decodeSavedPods(from: data)
            if restored.droppedCount > 0 {
                // Partial or total element decode failure: quarantine the raw
                // payload before any subsequent save overwrites `purah.pods`,
                // while keeping any entries that still decoded cleanly.
                defaults.set(data, forKey: "purah.pods.corrupt")
                DiagnosticLogger.shared.warn(
                    "Workspace",
                    "purah.pods dropped \(restored.droppedCount) undecodable entries; the original is kept under purah.pods.corrupt"
                )
            } else if restored.pods == nil {
                // Undecodable, as opposed to an empty-but-valid list. Keep the
                // bytes: the next save writes the default pods over this key,
                // so one added field would otherwise erase a hand-sculpted
                // layout with nothing left to recover from.
                defaults.set(data, forKey: "purah.pods.corrupt")
                DiagnosticLogger.shared.warn(
                    "Workspace",
                    "purah.pods could not be decoded; the original is kept under purah.pods.corrupt"
                )
            }

            if let savedPods = restored.pods, !savedPods.isEmpty {
                var merged = savedPods
                let savedIds = Set(savedPods.map(\.id))
                for var def in Self.defaultPods() where !savedIds.contains(def.id) {
                    if def.id == "ai" && !defaults.bool(forKey: "purah.didAutoInstallAIPlugin") {
                        def.isEnabled = true
                    } else {
                        def.isEnabled = false
                    }
                    merged.append(def)
                }
                // A backup or a hand-edited key can carry the same pod id
                // twice. The layout solvers key their result maps by id, and a
                // duplicate traps the process on the next reflow.
                var seenIds: Set<String> = []
                self.pods = merged.filter { seenIds.insert($0.id).inserted }
            }
        }

        var didRepairPods = false
        if !defaults.bool(forKey: "purah.didRepairLegacyAutoStacks_v1") {
            let legacyPattern = try? NSRegularExpression(pattern: #"^major_(left|right)_[0-9]+$"#)
            for idx in self.pods.indices {
                if let gid = self.pods[idx].majorGroupId {
                    let range = NSRange(location: 0, length: gid.utf16.count)
                    if legacyPattern?.firstMatch(in: gid, range: range) != nil {
                        self.pods[idx].majorGroupId = nil
                        didRepairPods = true
                    }
                }
            }
            defaults.set(true, forKey: "purah.didRepairLegacyAutoStacks_v1")
            normalizePageRanges(for: .left)
            normalizePageRanges(for: .right)
            didRepairPods = true
        }

        if !defaults.bool(forKey: "purah.didRestoreDefaultStacks_v0723") {
            let hasManualGroups = defaults.bool(forKey: "purah.didSeedMajorGroups.left") || defaults.bool(forKey: "purah.didSeedMajorGroups.right")
            if !hasManualGroups && self.pods.allSatisfy({ $0.majorGroupId == nil }) {
                applyDefaultStackGroups()
                didRepairPods = true
            }
            defaults.set(true, forKey: "purah.didRestoreDefaultStacks_v0723")
        }

        for edge in [MountEdge.left, MountEdge.right] {
            let edgePods = self.pods.filter { $0.edge == edge && $0.isEnabled }
            let groupedByPage = Dictionary(grouping: edgePods, by: { max(0, $0.pageIndex) })
            var needsNormalize = false
            for (_, pagePods) in groupedByPage {
                let sorted = pagePods.sorted { $0.range.start < $1.range.start }
                if sorted.count >= 2 {
                    for i in 1..<sorted.count {
                        if sorted[i].range.start < sorted[i - 1].range.end - 0.005 {
                            needsNormalize = true
                            break
                        }
                    }
                }
                let sumLengths = sorted.reduce(0.0) { $0 + $1.range.length }
                if sumLengths > 0.96 {
                    needsNormalize = true
                }
                if needsNormalize { break }
            }
            if needsNormalize {
                normalizePageRanges(for: edge)
                didRepairPods = true
            }
        }

        if let colors = defaults.dictionary(forKey: "purah.customPodColors") as? [String: String] {
            self.customPodColors = colors
        }

        if let storedWidths = defaults.dictionary(forKey: "purah.customPodWidths") {
            var parsedWidths: [String: Double] = [:]
            for (podId, rawWidth) in storedWidths {
                if let value = (rawWidth as? NSNumber)?.doubleValue, value.isFinite, value > 0 {
                    parsedWidths[podId] = value
                }
            }
            self.customPodWidths = parsedWidths
        }

        let savedRailW = defaults.double(forKey: "purah.railBarWidth")
        if savedRailW >= 4.0 {
            self.railBarWidth = savedRailW
        }

        // Migrate legacy root keys into ScopedPluginStorage partition
        if defaults.object(forKey: "purah.calendarMaxRailEvents") != nil {
            let legacy = defaults.integer(forKey: "purah.calendarMaxRailEvents")
            if legacy > 0 { self.calendarMaxRailEvents = legacy }
            defaults.removeObject(forKey: "purah.calendarMaxRailEvents")
        }
        if defaults.object(forKey: "purah.todoMaxRailTasks") != nil {
            let legacy = defaults.integer(forKey: "purah.todoMaxRailTasks")
            if legacy > 0 { self.todoMaxRailTasks = legacy }
            defaults.removeObject(forKey: "purah.todoMaxRailTasks")
        }
        if defaults.object(forKey: "purah.clipboardMaxRailItems") != nil {
            let legacy = defaults.integer(forKey: "purah.clipboardMaxRailItems")
            if legacy > 0 { self.clipboardMaxRailItems = legacy }
            defaults.removeObject(forKey: "purah.clipboardMaxRailItems")
        }
        if defaults.object(forKey: "purah.vitals.isDecomposed") != nil {
            let legacy = defaults.bool(forKey: "purah.vitals.isDecomposed")
            ScopedPluginStorage(pluginId: "vitals", defaults: defaults).set(legacy, forKey: "isDecomposed")
            defaults.removeObject(forKey: "purah.vitals.isDecomposed")
        }
        if let legacyArr = defaults.stringArray(forKey: "purah.vitals.enabledMetrics") {
            let parsed = legacyArr.compactMap { VitalsMetricType(rawValue: $0) }
            if !parsed.isEmpty {
                ScopedPluginStorage(pluginId: "vitals", defaults: defaults).setCodable(parsed, forKey: "enabledMetrics")
            }
            defaults.removeObject(forKey: "purah.vitals.enabledMetrics")
        }
        if let legacyData = defaults.data(forKey: "purah.vitals.thresholds") {
            if let decoded = try? JSONDecoder().decode(VitalsColorThresholds.self, from: legacyData) {
                ScopedPluginStorage(pluginId: "vitals", defaults: defaults).setCodable(decoded, forKey: "thresholds")
            } else {
                defaults.set(legacyData, forKey: "purah.vitals.thresholds.corrupt")
                DiagnosticLogger.shared.warn(
                    "Workspace",
                    "purah.vitals.thresholds could not be decoded; the original is kept under purah.vitals.thresholds.corrupt"
                )
            }
            defaults.removeObject(forKey: "purah.vitals.thresholds")
        }
        if defaults.object(forKey: "purah.scripts.isDecomposed") != nil {
            let legacy = defaults.bool(forKey: "purah.scripts.isDecomposed")
            ScopedPluginStorage(pluginId: "scripts", defaults: defaults).set(legacy, forKey: "isDecomposed")
            defaults.removeObject(forKey: "purah.scripts.isDecomposed")
        }
        if let legacyActionIds = defaults.stringArray(forKey: "purah.scripts.enabledActionIds") {
            ScopedPluginStorage(pluginId: "scripts", defaults: defaults).setCodable(legacyActionIds, forKey: "enabledActionIds")
            defaults.removeObject(forKey: "purah.scripts.enabledActionIds")
        }

        if defaults.object(forKey: "purah.isDynamicBreathingEnabled") != nil {
            self.isDynamicBreathingEnabled = defaults.bool(forKey: "purah.isDynamicBreathingEnabled")
        } else {
            self.isDynamicBreathingEnabled = true
        }

        if defaults.object(forKey: "purah.hotkey.keyCode") != nil,
           let code = UInt32(exactly: defaults.integer(forKey: "purah.hotkey.keyCode")),
           let mods = UInt32(exactly: defaults.integer(forKey: "purah.hotkey.modifiers")) {
            self.hotKeyShortcut = HotKeyShortcut(keyCode: code, modifiers: mods)
        }
        if defaults.object(forKey: "purah.sculptorHotkey.keyCode") != nil,
           let code = UInt32(exactly: defaults.integer(forKey: "purah.sculptorHotkey.keyCode")),
           let mods = UInt32(exactly: defaults.integer(forKey: "purah.sculptorHotkey.modifiers")) {
            self.sculptorHotKeyShortcut = HotKeyShortcut(keyCode: code, modifiers: mods)
        }
        if defaults.object(forKey: "purah.aiQuickAskHotKeyEnabled") != nil {
            self.isAIQuickAskHotKeyEnabled = defaults.bool(forKey: "purah.aiQuickAskHotKeyEnabled")
        } else {
            self.isAIQuickAskHotKeyEnabled = true
        }
        if let quickAskData = defaults.data(forKey: "purah.aiQuickAskHotKeyShortcut"),
           let decodedQuickAsk = try? JSONDecoder().decode(HotKeyShortcut.self, from: quickAskData) {
            self.aiQuickAskHotKeyShortcut = decodedQuickAsk
        } else {
            self.aiQuickAskHotKeyShortcut = .defaultAIQuickAskShortcut
        }

        if let modeStr = defaults.string(forKey: "purah.edgeTriggerMode"),
           let mode = EdgeTriggerMode(rawValue: modeStr) {
            self.edgeTriggerMode = mode
        }
        let legacyAlertStyle = defaults.string(forKey: "purah.alertStyle")
            .flatMap(PluginAlertStyle.init(rawValue:))
        if let legacyAlertStyle {
            self.alertStyle = legacyAlertStyle
        }
        if defaults.object(forKey: "purah.alertMasterEnabled") != nil {
            self.isAlertMasterEnabled = defaults.bool(forKey: "purah.alertMasterEnabled")
        } else {
            // Existing "Off" users chose silence, not a separate master switch.
            self.isAlertMasterEnabled = (legacyAlertStyle != .off)
        }
        if self.isAlertMasterEnabled && self.alertStyle == .off {
            self.alertStyle = .breathingBeacon
        }
        if let storedOverride = defaults.string(forKey: "purah.alertStyleOverride"),
           let style = PluginAlertStyle(rawValue: storedOverride),
           style != .off {
            self.alertStyleOverride = style
        } else if defaults.object(forKey: "purah.alertStyleOverride") == nil,
                  let legacyAlertStyle {
            switch legacyAlertStyle {
            case .subtleGlow, .sonarWave:
                self.alertStyleOverride = legacyAlertStyle
            case .breathingBeacon, .off:
                self.alertStyleOverride = nil
            }
        }
        if let storedChannels = defaults.stringArray(forKey: "purah.alertChannels") {
            self.alertChannels = Set(storedChannels.compactMap(AlertChannel.init(rawValue:)))
        } else {
            var channels = Set(AlertChannel.allCases)
            if defaults.object(forKey: "purah.isToastSoundEnabled") != nil,
               defaults.bool(forKey: "purah.isToastSoundEnabled") == false {
                channels.remove(.sound)
            }
            self.alertChannels = channels
        }
        if let disabledAlertPods = defaults.stringArray(forKey: "purah.alertDisabledPods") {
            self.disabledAlertPodIds = Set(disabledAlertPods)
        }
        if let storedPodChannels = defaults.dictionary(forKey: "purah.podAlertChannels") {
            var parsed: [String: Set<AlertChannel>] = [:]
            for (podId, rawChannels) in storedPodChannels {
                guard let rawChannels = rawChannels as? [String] else { continue }
                parsed[podId] = Set(rawChannels.compactMap(AlertChannel.init(rawValue:)))
            }
            self.podAlertChannels = parsed
        }
        if let storedPodStyles = defaults.dictionary(forKey: "purah.podAlertStyles") {
            var parsed: [String: PluginAlertStyle] = [:]
            for (podId, rawStyle) in storedPodStyles {
                // An unknown name (a style that was renamed or deleted) drops
                // that pod back to the default instead of failing the load.
                guard let rawStyle = rawStyle as? String,
                      let style = PluginAlertStyle(rawValue: rawStyle),
                      style != .off else { continue }
                parsed[podId] = style
            }
            self.podAlertStyles = parsed
        }
        if let storedPodSounds = defaults.dictionary(forKey: "purah.podAlertSounds") {
            var parsed: [String: ToastNotificationSound] = [:]
            for (podId, rawSound) in storedPodSounds {
                // A sound removed from the system falls back to the default
                // instead of leaving the pod with an unplayable override.
                guard let rawSound = rawSound as? String,
                      let sound = ToastNotificationSound(rawValue: rawSound) else { continue }
                parsed[podId] = sound
            }
            self.podAlertSounds = parsed
        }
        // The calendar's old per-plugin switches become its channel choices, once.
        if defaults.object(forKey: "purah.alertChannels") == nil {
            let calendarStorage = ScopedPluginStorage(pluginId: "calendar", defaults: defaults)
            let legacyGlow = calendarStorage.codable(forKey: "isEventGlowAlertEnabled", as: Bool.self) ?? true
            let legacyToast = defaults.object(forKey: "purah.isEventToastAlertEnabled")
                .map { _ in defaults.bool(forKey: "purah.isEventToastAlertEnabled") } ?? true
            var calendarChannels = self.podAlertChannels["calendar"] ?? Set(AlertChannel.allCases)
            if !legacyGlow { calendarChannels.remove(.railEffect) }
            if !legacyToast { calendarChannels.remove(.toast) }
            if calendarChannels != Set(AlertChannel.allCases) {
                self.podAlertChannels["calendar"] = calendarChannels
            }
        }
        if let quietData = defaults.data(forKey: "purah.quietHours") {
            if let decoded = try? JSONDecoder().decode(QuietHours.self, from: quietData) {
                // Assign the backing storage directly: the `didSet` would write it
                // straight back to disk during a load.
                _quietHours = decoded
            } else {
                defaults.set(quietData, forKey: "purah.quietHours.corrupt")
                DiagnosticLogger.shared.warn(
                    "Workspace",
                    "purah.quietHours could not be decoded; the original is kept under purah.quietHours.corrupt"
                )
            }
        }
        if defaults.object(forKey: "purah.appFocusSettings") != nil {
            // The per-app page rules this build replaced are gone. The blob is
            // removed rather than merely ignored so a stale rules dictionary
            // cannot confuse a future migration.
            defaults.removeObject(forKey: "purah.appFocusSettings")
        }
        if defaults.object(forKey: "purah.isAppProfileSwitchingEnabled") != nil {
            self.isAppProfileSwitchingEnabled = defaults.bool(forKey: "purah.isAppProfileSwitchingEnabled")
        }
        if let profileData = defaults.data(forKey: "purah.contextProfiles") {
            if let decoded = try? JSONDecoder().decode(ContextProfileStore.self, from: profileData) {
                _contextProfiles = decoded
            } else {
                defaults.set(profileData, forKey: "purah.contextProfiles.corrupt")
                DiagnosticLogger.shared.warn(
                    "Workspace",
                    "purah.contextProfiles could not be decoded; the original is kept under purah.contextProfiles.corrupt"
                )
            }
        }
        if let dispModeStr = defaults.string(forKey: "purah.displayTargetMode"),
           let dispMode = DisplayTargetMode(rawValue: dispModeStr) {
            self.displayTargetMode = dispMode
        }

        if let sensStr = defaults.string(forKey: "purah.edgeTriggerSensitivity"),
           let sens = EdgeTriggerSensitivity(rawValue: sensStr) {
            self.edgeTriggerSensitivity = sens
        }
        let dwellMs = defaults.double(forKey: "purah.customInitialDwellMs")
        if dwellMs > 0 { self.customInitialDwellMs = dwellMs }
        let graceMs = defaults.double(forKey: "purah.customExitGraceMs")
        if graceMs > 0 { self.customExitGraceMs = graceMs }
        let corridorPt = defaults.double(forKey: "purah.customCatchCorridorPt")
        if corridorPt > 0 { self.customCatchCorridorPt = corridorPt }
        let pushForce = defaults.double(forKey: "purah.customPushForceThreshold")
        if pushForce > 0 { self.customPushForceThreshold = pushForce }
        let barrier = defaults.double(forKey: "purah.customPushResistanceBarrier")
        if barrier >= 15.0 && barrier <= 150.0 {
            self.customPushResistanceBarrier = barrier
        } else {
            self.customPushResistanceBarrier = 24.0
        }

        if let soundStr = defaults.string(forKey: "purah.toastNotificationSound"),
           let sound = ToastNotificationSound(rawValue: soundStr) {
            self.toastNotificationSound = sound
        }
        if defaults.object(forKey: "purah.isTrackpadHapticsEnabled") != nil {
            self.isTrackpadHapticsEnabled = defaults.bool(forKey: "purah.isTrackpadHapticsEnabled")
        }
        if defaults.object(forKey: "purah.isDrawerPopHapticEnabled") != nil {
            self.isDrawerPopHapticEnabled = defaults.bool(forKey: "purah.isDrawerPopHapticEnabled")
        }
        if defaults.object(forKey: "purah.isControlHapticEnabled") != nil {
            self.isControlHapticEnabled = defaults.bool(forKey: "purah.isControlHapticEnabled")
        }

        primePluginSettingCaches()

        if didRepairPods {
            savePersistentState()
        }
    }

    public func savePersistentState() {
        let defaults = userDefaults
        if let data = try? JSONEncoder().encode(pods) {
            defaults.set(data, forKey: "purah.pods")
        }
        defaults.set(customPodColors, forKey: "purah.customPodColors")
        defaults.set(customPodWidths, forKey: "purah.customPodWidths")
        defaults.set(railBarWidth, forKey: "purah.railBarWidth")
        defaults.set(isDynamicBreathingEnabled, forKey: "purah.isDynamicBreathingEnabled")
        defaults.set(Int(hotKeyShortcut.keyCode), forKey: "purah.hotkey.keyCode")
        defaults.set(Int(hotKeyShortcut.modifiers), forKey: "purah.hotkey.modifiers")
        defaults.set(Int(sculptorHotKeyShortcut.keyCode), forKey: "purah.sculptorHotkey.keyCode")
        defaults.set(Int(sculptorHotKeyShortcut.modifiers), forKey: "purah.sculptorHotkey.modifiers")
        defaults.set(isAIQuickAskHotKeyEnabled, forKey: "purah.aiQuickAskHotKeyEnabled")
        if let quickAskData = try? JSONEncoder().encode(aiQuickAskHotKeyShortcut) {
            defaults.set(quickAskData, forKey: "purah.aiQuickAskHotKeyShortcut")
        }
        defaults.set(displayTargetMode.rawValue, forKey: "purah.displayTargetMode")
        defaults.set(showInFullScreenSpaces, forKey: Self.showInFullScreenSpacesDefaultsKey)
        defaults.set(edgeTriggerMode.rawValue, forKey: "purah.edgeTriggerMode")
        if let alertStyleOverride {
            defaults.set(alertStyleOverride.rawValue, forKey: "purah.alertStyleOverride")
        } else {
            defaults.removeObject(forKey: "purah.alertStyleOverride")
        }
        defaults.set(isAlertMasterEnabled, forKey: "purah.alertMasterEnabled")
        defaults.set(alertChannels.map(\.rawValue).sorted(), forKey: "purah.alertChannels")
        defaults.set(disabledAlertPodIds.sorted(), forKey: "purah.alertDisabledPods")
        defaults.set(
            podAlertChannels.mapValues { $0.map(\.rawValue).sorted() },
            forKey: "purah.podAlertChannels"
        )
        defaults.set(
            podAlertStyles.mapValues(\.rawValue),
            forKey: "purah.podAlertStyles"
        )
        defaults.set(
            podAlertSounds.mapValues(\.rawValue),
            forKey: "purah.podAlertSounds"
        )
        if let quietData = try? JSONEncoder().encode(quietHours) {
            defaults.set(quietData, forKey: "purah.quietHours")
        }
        if let profileData = try? JSONEncoder().encode(contextProfiles) {
            defaults.set(profileData, forKey: "purah.contextProfiles")
        }
        defaults.set(isAppProfileSwitchingEnabled, forKey: "purah.isAppProfileSwitchingEnabled")
        defaults.set(isToastSoundEnabled, forKey: "purah.isToastSoundEnabled")
        defaults.set(toastNotificationSound.rawValue, forKey: "purah.toastNotificationSound")
        defaults.set(isTrackpadHapticsEnabled, forKey: "purah.isTrackpadHapticsEnabled")
        defaults.set(isDrawerPopHapticEnabled, forKey: "purah.isDrawerPopHapticEnabled")
        defaults.set(isControlHapticEnabled, forKey: "purah.isControlHapticEnabled")
        defaults.set(edgeTriggerSensitivity.rawValue, forKey: "purah.edgeTriggerSensitivity")
        defaults.set(customInitialDwellMs, forKey: "purah.customInitialDwellMs")
        defaults.set(customExitGraceMs, forKey: "purah.customExitGraceMs")
        defaults.set(customCatchCorridorPt, forKey: "purah.customCatchCorridorPt")
        defaults.set(customPushForceThreshold, forKey: "purah.customPushForceThreshold")
        defaults.set(customPushResistanceBarrier, forKey: "purah.customPushResistanceBarrier")
    }


    public func scheduleSavePersistentState() {
        if Self.isTestingEnvironment {
            savePersistentState()
            return
        }
        debouncedSaveTask?.cancel()
        debouncedSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.savePersistentState()
        }
    }

    /// Puts every persisted setting back to what a fresh install has.
    ///
    /// A factory reset used to clear the keys and call the caller-supplied
    /// handful of assignments, then save. `savePersistentState` writes *every*
    /// property, so everything the caller forgot (profiles, quiet hours, alert
    /// style, toast settings, trigger tuning, …) was deleted from disk and
    /// immediately written back — a reset that reset almost nothing.
    ///
    /// Every property here is one `savePersistentState` persists, set to the
    /// value its declaration gives a new store. Add a field to the save and it
    /// has to be added here; `FactoryResetTests` checks the whole list.
    package func applyFreshInstallDefaults() {
        pods = Self.defaultPods()
        customPodColors = [:]
        customPodWidths = [:]
        railBarWidth = 4.0
        isDynamicBreathingEnabled = true
        hotKeyShortcut = .defaultShortcut
        sculptorHotKeyShortcut = .defaultSculptorShortcut
        isAIQuickAskHotKeyEnabled = true
        aiQuickAskHotKeyShortcut = .defaultAIQuickAskShortcut
        displayTargetMode = .followCursor
        showInFullScreenSpaces = true
        edgeTriggerMode = .hoverDwell
        alertStyle = .breathingBeacon
        alertStyleOverride = nil
        isAlertMasterEnabled = true
        alertChannels = Set(AlertChannel.allCases)
        disabledAlertPodIds.removeAll()
        podAlertChannels.removeAll()
        podAlertStyles.removeAll()
        podAlertSounds.removeAll()
        // Backing storage, so the setters do not save halfway through a reset.
        _quietHours = QuietHours()
        _contextProfiles = ContextProfileStore()
        isAppProfileSwitchingEnabled = false
        toastNotificationSound = .glass
        isTrackpadHapticsEnabled = true
        isDrawerPopHapticEnabled = true
        isControlHapticEnabled = true
        edgeTriggerSensitivity = .balanced
        customInitialDwellMs = 80.0
        customExitGraceMs = 180.0
        customCatchCorridorPt = 50.0
        customPushForceThreshold = 380.0
        customPushResistanceBarrier = 24.0

        leftRailPage = 0
        rightRailPage = 0
        pinnedDrawerItemIds.removeAll()
        _musicTrack = .empty
        dismissActiveDrawer()
        invalidateLayoutCache()
    }
}
