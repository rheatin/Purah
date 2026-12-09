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
            drawerWidthMode: drawerWidthMode,
            fixedDrawerWidth: fixedDrawerWidth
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
        drawerWidthMode = profile.drawerWidthMode
        fixedDrawerWidth = profile.fixedDrawerWidth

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
            && drawerWidthMode == profile.drawerWidthMode
            && fixedDrawerWidth == profile.fixedDrawerWidth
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
}
