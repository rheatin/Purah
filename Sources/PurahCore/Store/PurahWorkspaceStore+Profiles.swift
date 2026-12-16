// Sources/PurahCore/Store/PurahWorkspaceStore+Profiles.swift
import Foundation

/// Context profiles: capture, apply, delete, rename and trigger bindings.
///
/// Split out of `PurahWorkspaceStore` so profile editing does not sit in the
/// middle of the rail's own state machine.

extension PurahWorkspaceStore {
    // MARK: - Context profiles

    public var contextProfiles: ContextProfileStore {
        get { _contextProfiles }
        set {
            guard newValue != _contextProfiles else { return }
            _contextProfiles = newValue
            savePersistentState()
        }
    }

    /// Captures the current arrangement as a profile.
    ///
    /// Reads the live layout rather than the persisted blob, so an unsaved
    /// hand-sculpt is included. `savePersistentState` is called first so the
    /// profile and the on-disk state agree.
    public func captureProfile(named name: String) -> ContextProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty
            ? _contextProfiles.uniqueName(basedOn: "profile.defaultName".localized)
            : trimmed
        return ContextProfile(
            name: finalName,
            pods: pods,
            customPodColors: customPodColors,
            pinnedDrawerItemIds: pinnedDrawerItemIds,
            externalDecomposedStates: externalDecomposedSnapshot,
            customPodWidths: customPodWidths
        )
    }

    /// Saves the current arrangement as a new profile and selects it.
    @discardableResult
    public func saveProfile(named name: String) -> ContextProfile {
        var store = _contextProfiles
        let profile = captureProfile(named: store.uniqueName(basedOn: name.trimmingCharacters(in: .whitespacesAndNewlines)))
        store.profiles.append(profile)
        store.activeProfileId = profile.id
        contextProfiles = store
        return profile
    }

    /// Overwrites an existing profile with the current arrangement.
    public func updateProfile(id: UUID) {
        guard let index = _contextProfiles.profiles.firstIndex(where: { $0.id == id }) else { return }
        var store = _contextProfiles
        let captured = captureProfile(named: store.profiles[index].name)
        // Keep the identity and creation date; only the arrangement moves.
        var updated = captured
        updated.id = store.profiles[index].id
        updated.createdAt = store.profiles[index].createdAt
        updated.updatedAt = Date()
        store.profiles[index] = updated
        store.activeProfileId = id
        contextProfiles = store
    }

    /// Applies a profile to the live layout.
    ///
    /// Pods are restored wholesale, including their heights. A pod that exists
    /// in the profile but whose plugin has since been uninstalled is still
    /// restored: `pruneOrphanedPods` owns that decision and runs at the moment
    /// it can actually tell (after registration), so dropping it here would
    /// race a plugin that is merely slow to load.
    public func applyProfile(id: UUID) {
        guard let profile = _contextProfiles.profiles.first(where: { $0.id == id }) else { return }

        // The outgoing profile is a live workspace: edits made while it was in
        // force belong to it. Flushing here — rather than waiting for a save —
        // is what keeps those edits from being written into the profile we are
        // about to switch to.
        //
        // Only when actually *leaving* it: re-applying the profile that is
        // already active is the user asking for its saved arrangement back, and
        // absorbing the current layout first would make Apply do nothing.
        if _contextProfiles.activeProfileId != id {
            flushProfileWriteBack()
        }

        isApplyingProfile = true
        defer { isApplyingProfile = false }

        pods = profile.pods
        customPodColors = profile.customPodColors
        pinnedDrawerItemIds = profile.pinnedDrawerItemIds
        restoreExternalDecomposed(profile.externalDecomposedStates)
        customPodWidths = profile.customPodWidths

        var store = _contextProfiles
        store.activeProfileId = id
        _contextProfiles = store

        // An open drawer belongs to a pod from the layout that was just
        // replaced. Leaving the id set would leave the rail hovering a pod that
        // the new profile may not even mount.
        if let openPodId = activeDrawerPodId,
           profile.pods.first(where: { $0.id == openPodId })?.isEnabled != true {
            activeDrawerPodId = nil
            activeDrawerItemId = nil
        }
        if let pendingId = pendingHoverPodId,
           profile.pods.first(where: { $0.id == pendingId })?.isEnabled != true {
            pendingHoverPodId = nil
        }

        invalidateLayoutCache()
        savePersistentState()
        onWindowsRebuildNeeded?()
    }

    /// Whether the live layout currently matches a profile exactly.
    ///
    /// This — not `activeProfileId` — is what decides if "Apply" has anything
    /// left to do. `activeProfileId` only records which profile was last saved
    /// or applied; the user can rearrange the rail right after, at which point
    /// applying that same profile is exactly what they want and must be
    /// possible.
    public func layoutMatches(profile: ContextProfile) -> Bool {
        pods == profile.pods
            && customPodColors == profile.customPodColors
            && pinnedDrawerItemIds == profile.pinnedDrawerItemIds
            && customPodWidths == profile.customPodWidths
    }

    public func deleteProfile(id: UUID) {
        var store = _contextProfiles
        store.remove(profileId: id)
        contextProfiles = store
    }

    public func renameProfile(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = _contextProfiles.profiles.firstIndex(where: { $0.id == id }) else { return }
        // Reject a name another profile already uses; the association list and
        // the picker both key on it visually.
        guard !_contextProfiles.profiles.contains(where: { $0.id != id && $0.nameMatches(trimmed) }) else { return }
        var store = _contextProfiles
        store.profiles[index].name = trimmed
        store.profiles[index].updatedAt = Date()
        contextProfiles = store
    }

    public func assignTrigger(_ trigger: ProfileTrigger, to profileId: UUID) {
        var store = _contextProfiles
        store.triggers[trigger] = profileId
        contextProfiles = store
    }

    // MARK: - Frontmost-app profile switching

    /// True while the rail must not be rearranged: an open drawer or the live
    /// sculptor is using the layout the person is looking at right now.
    public var isRailBusy: Bool {
        activeDrawerPodId != nil || activeDrawerItemId != nil || isLiveRailEditingMode
    }

    /// Switches to a profile on behalf of a trigger.
    ///
    /// - Returns: `true` when the layout is now that profile, `false` when the
    ///   switch is waiting for the rail to go idle.
    @discardableResult
    public func switchProfile(id: UUID, deferWhileBusy: Bool = true) -> Bool {
        guard id != _contextProfiles.activeProfileId else {
            // Already there. A switch held earlier for some other profile is
            // stale now — the app that asked for it is no longer frontmost — so
            // it must not land when the drawer closes.
            pendingProfileId = nil
            return true
        }
        guard _contextProfiles.profiles.contains(where: { $0.id == id }) else { return false }
        if deferWhileBusy && isRailBusy {
            pendingProfileId = id
            return false
        }
        pendingProfileId = nil
        applyProfile(id: id)
        return true
    }

    /// Applies a switch that was held back.
    ///
    /// Called from the places the rail can become idle, so a held switch never
    /// outlives the drawer or sculptor that caused it.
    public func flushPendingProfileSwitchIfIdle() {
        guard !isApplyingProfile, let id = pendingProfileId, !isRailBusy else { return }
        pendingProfileId = nil
        applyProfile(id: id)
    }

    public func setDefaultProfile(id: UUID?) {
        var store = _contextProfiles
        guard store.defaultProfileId != id else { return }
        if let id, !store.profiles.contains(where: { $0.id == id }) { return }
        store.defaultProfileId = id
        contextProfiles = store
    }

    /// Adds an app to a profile's whitelist.
    ///
    /// An app belongs to at most one profile, so this moves it when a different
    /// profile had already claimed it.
    public func assignApp(bundleId: String, to profileId: UUID) {
        var store = _contextProfiles
        guard store.profiles.contains(where: { $0.id == profileId }),
              store.profileId(forApp: bundleId) != profileId else { return }
        store.setAppTrigger(bundleId: bundleId, profileId: profileId)
        contextProfiles = store
    }

    public func removeAppTrigger(bundleId: String) {
        var store = _contextProfiles
        guard store.profileId(forApp: bundleId) != nil else { return }
        store.removeAppTrigger(bundleId: bundleId)
        contextProfiles = store
    }

    /// Writes the live layout back into the active profile, on the way out.
    ///
    /// The active profile is a workspace, not a frozen snapshot: the next app
    /// change replaces the whole layout, so an edit that is not written back
    /// when the profile is left is gone. It is deliberately *not* called on
    /// every save — a profile that absorbed every drag would make "Apply" a
    /// no-op and the saved arrangement unrecoverable.
    public func flushProfileWriteBack() {
        guard !isApplyingProfile, !isWritingBackProfile else { return }
        guard let id = _contextProfiles.activeProfileId,
              let index = _contextProfiles.profiles.firstIndex(where: { $0.id == id }) else { return }
        let existing = _contextProfiles.profiles[index]
        guard !layoutMatches(profile: existing) else { return }

        var captured = captureProfile(named: existing.name)
        captured.id = existing.id
        captured.createdAt = existing.createdAt
        captured.updatedAt = Date()

        var store = _contextProfiles
        store.profiles[index] = captured
        isWritingBackProfile = true
        _contextProfiles = store
        isWritingBackProfile = false

        // Written straight to disk: going through the `contextProfiles` setter
        // would call `savePersistentState`, which calls back into this method.
        if let data = try? JSONEncoder().encode(store) {
            userDefaults.set(data, forKey: "purah.contextProfiles")
        }
    }
}
