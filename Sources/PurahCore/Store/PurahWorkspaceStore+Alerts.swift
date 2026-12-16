// Sources/PurahCore/Store/PurahWorkspaceStore+Alerts.swift
import Foundation

/// Attention alerts, quiet hours, vitals breach evaluation, and sensory
/// feedback routing. Backed by the `@Observable` `PurahAlertStore` sub-store.
extension PurahWorkspaceStore {
    // MARK: - Alert & Sensory Forwarding Properties

    /// Legacy persisted style, read only while migrating older defaults.
    /// Rendering resolves `alertStyleOverride` plus each plugin's declaration.
    public var alertStyle: PluginAlertStyle {
        get { alerts.alertStyle }
        set { alerts.alertStyle = newValue }
    }

    /// `nil` follows each plugin's declared edge voice.
    public var alertStyleOverride: PluginAlertStyle? {
        get { alerts.alertStyleOverride }
        set { alerts.alertStyleOverride = newValue }
    }

    public var isAlertMasterEnabled: Bool {
        get { alerts.isAlertMasterEnabled }
        set { alerts.isAlertMasterEnabled = newValue }
    }

    public var alertChannels: Set<AlertChannel> {
        get { alerts.alertChannels }
        set { alerts.alertChannels = newValue }
    }

    /// Per-pod channel choices. A missing key means every channel is allowed.
    public var podAlertChannels: [String: Set<AlertChannel>] {
        get { alerts.podAlertChannels }
        set { alerts.podAlertChannels = newValue }
    }

    /// Per-pod edge style. A missing key means "follow the default" — the
    /// global override, or the style the plugin itself declares.
    public var podAlertStyles: [String: PluginAlertStyle] {
        get { alerts.podAlertStyles }
        set { alerts.podAlertStyles = newValue }
    }

    /// Per-pod sound overrides. A missing key follows the default sound.
    public var podAlertSounds: [String: ToastNotificationSound] {
        get { alerts.podAlertSounds }
        set { alerts.podAlertSounds = newValue }
    }

    /// Pods whose alerts the person silenced individually.
    public var disabledAlertPodIds: Set<String> {
        get { alerts.disabledAlertPodIds }
        set { alerts.disabledAlertPodIds = newValue }
    }

    public var activePluginAlertIds: Set<String> {
        get { alerts.activePluginAlertIds }
        set { alerts.activePluginAlertIds = newValue }
    }

    public var activePluginAlerts: [String: PurahPluginAlertRecord] {
        get { alerts.activePluginAlerts }
        set { alerts.activePluginAlerts = newValue }
    }

    public var acknowledgedAlertIds: Set<String> {
        get { alerts.acknowledgedAlertIds }
        set { alerts.acknowledgedAlertIds = newValue }
    }

    public var notifiedToastEventIds: Set<String> {
        get { alerts.notifiedToastEventIds }
        set { alerts.notifiedToastEventIds = newValue }
    }

    public var announcedAlertIds: Set<String> {
        get { alerts.announcedAlertIds }
        set { alerts.announcedAlertIds = newValue }
    }

    public var liveVitalsBreaches: [(id: String, message: String)] {
        alerts.liveVitalsBreaches
    }

    package var _quietHours: QuietHours {
        get { alerts._quietHours }
        set { alerts._quietHours = newValue }
    }

    public var quietHours: QuietHours {
        get { alerts._quietHours }
        set {
            guard newValue != alerts._quietHours else { return }
            alerts._quietHours = newValue
            invalidateLayoutCache()
            savePersistentState()
        }
    }

    /// True when attention-demanding behaviour should be held back right now.
    public func isQuietNow(at date: Date = Date()) -> Bool {
        quietHours.isActive(at: date)
    }

    public var toastNotificationSound: ToastNotificationSound {
        get { alerts.toastNotificationSound }
        set { alerts.toastNotificationSound = newValue }
    }

    public var isTrackpadHapticsEnabled: Bool {
        get { alerts.isTrackpadHapticsEnabled }
        set { alerts.isTrackpadHapticsEnabled = newValue }
    }

    public var isDrawerPopHapticEnabled: Bool {
        get { alerts.isDrawerPopHapticEnabled }
        set { alerts.isDrawerPopHapticEnabled = newValue }
    }

    public var isControlHapticEnabled: Bool {
        get { alerts.isControlHapticEnabled }
        set { alerts.isControlHapticEnabled = newValue }
    }

    // Sensory Feedback Settings
    /// Backwards-compatible name for the sound channel.
    ///
    /// The old key and the Sensory card both used this property; it now reads
    /// and writes the one channel set so the two can never disagree.
    public var isToastSoundEnabled: Bool {
        get { alertChannels.contains(.sound) }
        set {
            if newValue {
                alertChannels.insert(.sound)
            } else {
                alertChannels.remove(.sound)
            }
            scheduleSavePersistentState()
        }
    }

    @discardableResult
    public func triggerEdgePopHaptic(isInitialOpen: Bool = true, now: Date = Date()) -> Bool {
        SensoryFeedbackService.shared.performEdgePopHaptic(
            triggerMode: edgeTriggerMode,
            enabled: isTrackpadHapticsEnabled && isDrawerPopHapticEnabled,
            isInitialOpen: isInitialOpen,
            now: now
        )
    }

    @discardableResult
    public func triggerControlHaptic(_ type: PurahHapticType = .alignment) -> Bool {
        SensoryFeedbackService.shared.performActionHaptic(
            type,
            enabled: isTrackpadHapticsEnabled && isControlHapticEnabled
        )
    }

    @discardableResult
    public func triggerToastSound() -> Bool {
        SensoryFeedbackService.shared.playToastSound(
            toastNotificationSound,
            enabled: isToastSoundEnabled
        )
    }

    @discardableResult
    public func triggerToastSound(forPodId podId: String) -> Bool {
        SensoryFeedbackService.shared.playToastSound(
            resolvedAlertSound(forPodId: podId),
            enabled: isToastSoundEnabled
        )
    }

    @discardableResult
    public func previewToastSound() -> Bool {
        _ = triggerControlHaptic(.alignment)
        return SensoryFeedbackService.shared.playToastSound(
            toastNotificationSound,
            enabled: true
        )
    }

    /// Alert bookkeeping is keyed by item id and never persisted, so without a
    /// bound these sets grow for every event the user has ever acknowledged
    /// during a session. They are pruned once they exceed this many entries.
    private static let alertIDRetentionLimit = 256

    /// Drops acknowledgements and toast receipts that no longer refer to
    /// anything live: departed calendar events, removed pods, and the fixed
    /// set of vitals metric ids are the only ids worth keeping.
    public func pruneStaleAlertIDs(force: Bool = false) {
        guard force
            || acknowledgedAlertIds.count > Self.alertIDRetentionLimit
            || notifiedToastEventIds.count > Self.alertIDRetentionLimit else { return }
        let liveEventIDs = Set(_calendarEvents.map(\.id))
        let podIDs = Set(pods.map(\.id))
        func isLive(_ id: String) -> Bool {
            liveEventIDs.contains(id) || podIDs.contains(id) || id.hasPrefix("vitals-")
        }
        acknowledgedAlertIds = acknowledgedAlertIds.filter(isLive)
        notifiedToastEventIds = notifiedToastEventIds.filter(isLive)
    }

    public func acknowledgeAlert(id: String) {
        acknowledgedAlertIds.insert(id)
        pruneStaleAlertIDs()
    }

    public func isAlertAcknowledged(id: String) -> Bool {
        acknowledgedAlertIds.contains(id)
    }

    public func resetAlertAcknowledgment(id: String) {
        acknowledgedAlertIds.remove(id)
    }

    public func setPluginAlert(id: String, isAlerting: Bool) {
        if isAlerting {
            activePluginAlertIds.insert(id)
            acknowledgedAlertIds.remove(id)
            // Acknowledging before the next monitor tick consumes the old
            // edge. A new trigger is a new edge and must be deliverable.
            notifiedToastEventIds.remove(id)
        } else {
            activePluginAlertIds.remove(id)
            activePluginAlerts.removeValue(forKey: id)
        }
    }

    public func setPluginAlert(
        id: String,
        title: String,
        severity: PurahPluginAlertSeverity = .warning
    ) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "alert.message.generic".localized : trimmed
        activePluginAlerts[id] = PurahPluginAlertRecord(
            pluginId: id,
            title: resolvedTitle,
            severity: severity
        )
        setPluginAlert(id: id, isAlerting: true)
    }

    public func clearPluginAlert(id: String) {
        activePluginAlerts.removeValue(forKey: id)
        setPluginAlert(id: id, isAlerting: false)
    }

    public func triggerAlert(id: String) {
        setPluginAlert(id: id, isAlerting: true)
    }

    public func isAlertEnabled(forPodId podId: String) -> Bool {
        isAlertMasterEnabled && !disabledAlertPodIds.contains(podId)
    }

    public func isAlertChannelEnabled(_ channel: AlertChannel) -> Bool {
        isAlertMasterEnabled && alertChannels.contains(channel)
    }

    public func allowedChannels(forPodId podId: String) -> Set<AlertChannel> {
        podAlertChannels[podId] ?? Set(AlertChannel.allCases)
    }

    public func isAlertChannelEnabled(_ channel: AlertChannel, forPodId podId: String) -> Bool {
        isAlertEnabled(forPodId: podId)
            && alertChannels.contains(channel)
            && allowedChannels(forPodId: podId).contains(channel)
    }

    public func setAlertChannel(_ channel: AlertChannel, isEnabled: Bool, forPodId podId: String) {
        var channels = allowedChannels(forPodId: podId)
        if isEnabled {
            channels.insert(channel)
        } else {
            channels.remove(channel)
        }
        podAlertChannels[podId] = channels
        scheduleSavePersistentState()
    }

    public func setAlertEnabled(_ enabled: Bool, forPodId podId: String) {
        let wasDisabled = disabledAlertPodIds.contains(podId)
        if enabled {
            if allowedChannels(forPodId: podId).isEmpty {
                podAlertChannels[podId] = Set(AlertChannel.allCases)
            }
            disabledAlertPodIds.remove(podId)
            // An event that arrived while the pod was silenced must not replay
            // the moment the switch is turned back on.
            if wasDisabled {
                acknowledgeAllAlerts(forPodId: podId)
            }
        } else {
            disabledAlertPodIds.insert(podId)
            acknowledgeAllAlerts(forPodId: podId)
        }
        scheduleSavePersistentState()
    }

    /// The raw alarm state, before the person's presentation choices.
    private func hasActiveAlertEvent(podId: String) -> Bool {
        if activePluginAlertIds.contains(podId) && !isAlertAcknowledged(id: podId) {
            return true
        }
        if podId == "calendar" {
            // The window is the person's setting. A hardcoded 15 minutes lit
            // the rail for an event the drawer did not consider imminent.
            if !calendarAlertEvents(now: Date()).isEmpty {
                return true
            }
        }
        if podId == "vitals" {
            if !vitalsAlertBreaches().isEmpty {
                return true
            }
        }
        return false
    }

    public func isPodAlerting(podId: String) -> Bool {
        hasActiveAlertEvent(podId: podId)
            && isAlertChannelEnabled(.railEffect, forPodId: podId)
    }

    /// True when any enabled pod on either rail currently demands attention.
    ///
    /// Reading through `isPodAlerting` keeps this in sync with plugin alerts,
    /// calendar events, vitals thresholds, and the shared acknowledgment set.
    public var isAnyRailAlerting: Bool {
        return pods.contains { $0.isEnabled && isPodAlerting(podId: $0.id) }
    }

    public func isAnyRailAlerting(on edge: MountEdge) -> Bool {
        pods.contains { $0.isEnabled && $0.edge == edge && isPodAlerting(podId: $0.id) }
    }

    public func acknowledgeAllAlerts(forPodId podId: String) {
        var acknowledgedIDs: Set<String> = []
        if podId == "calendar" {
            acknowledgedIDs.insert(podId)
            for event in _calendarEvents where (event.isOngoing || event.isImminent(leadTime: calendarAlertLeadTime)) {
                acknowledgedIDs.insert(event.id)
            }
        } else if podId == "vitals" {
            // Only the metrics breaching right now. Acknowledging the pod used to
            // store every metric id plus a pod-level receipt, so a metric that
            // started an hour later stayed silent for the rest of the session.
            // Each metric's receipt ends with that metric, in
            // `clearExpiredAcknowledgment`.
            acknowledgedIDs.formUnion(vitalsRawBreaches().map(\.id))
        } else {
            acknowledgedIDs.insert(podId)
        }
        acknowledgedAlertIds.formUnion(acknowledgedIDs)
        // Acknowledgment means the person saw the alert. If the monitor has
        // not ticked yet, consume it now so it cannot arrive a frame later.
        notifiedToastEventIds.formUnion(acknowledgedIDs)
    }

    /// Returns the set of page indices (0..<pages.count) on `edge` that contain at least one alerting pod.
    public func alertingPageIndices(for edge: MountEdge, totalHeight: Double) -> Set<Int> {
        let pages = paginatedPods(for: edge, totalHeight: totalHeight)
        var result: Set<Int> = []
        for (pIdx, pagePods) in pages.enumerated() {
            if pagePods.contains(where: { isPodAlerting(podId: $0.id) }) {
                result.insert(pIdx)
            }
        }
        return result
    }

    /// Returns the first alerting pod on a non-current page for `edge`, if any.
    public func firstOffPageAlertingPod(for edge: MountEdge, totalHeight: Double) -> (pageIndex: Int, pod: SlotPod)? {
        let pages = paginatedPods(for: edge, totalHeight: totalHeight)
        guard pages.count > 1 else { return nil }
        let curPage = min(max(currentRailPage(for: edge), 0), pages.count - 1)
        for (pIdx, pagePods) in pages.enumerated() where pIdx != curPage {
            if let alertingPod = pagePods.first(where: { isPodAlerting(podId: $0.id) }) {
                return (pIdx, alertingPod)
            }
        }
        return nil
    }

    /// The single delivery entry point for every alert channel.
    ///
    /// Reading `isPodAlerting` must never deliver anything: it runs on every
    /// render and every layout pass. Delivery happens here, from one caller,
    /// so a new channel cannot quietly acquire a second path.
    public func deliverAlert(forPodId podId: String, id: String, message: String, icon: String? = nil) {
        deliverAlert(forPodId: podId, id: id, message: message, icon: icon, now: Date())
    }

    package func deliverAlert(
        forPodId podId: String,
        id: String,
        message: String,
        icon: String?,
        now: Date
    ) {
        guard !notifiedToastEventIds.contains(id) else { return }

        // A silenced pod consumes the event instead of holding it. Re-enabling
        // the switch must not replay something that arrived while it was off.
        guard isAlertEnabled(forPodId: podId) else {
            notifiedToastEventIds.insert(id)
            pruneStaleAlertIDs()
            return
        }

        // A toast is the most intrusive thing this app does, so quiet hours
        // suppress it outright. The id is still consumed: replaying the same
        // toast when the window ends would be a backlog dump of everything
        // that happened while the user was away.
        guard !isQuietNow(at: now) else {
            notifiedToastEventIds.insert(id)
            pruneStaleAlertIDs()
            return
        }

        notifiedToastEventIds.insert(id)
        pruneStaleAlertIDs()

        if isAlertChannelEnabled(.toast, forPodId: podId) {
            onAlertToast?(message, icon)
        }
        if isAlertChannelEnabled(.sound, forPodId: podId) {
            onAlertSound?(podId)
        }
    }

    /// The style a pod actually speaks. The order is the whole point: the
    /// person's pick for this pod, then the global default, then what the
    /// plugin declares, then the quietest style.
    ///
    /// There is deliberately no `podId`-less overload: a call site that forgot
    /// the pod would silently ignore the per-pod choice, which is the bug this
    /// parameter exists to prevent.
    public func resolvedAlertStyle(declared: PluginAlertStyle?, podId: String) -> PluginAlertStyle {
        podAlertStyles[podId] ?? alertStyleOverride ?? declared ?? .subtleGlow
    }

    /// `nil` removes the pod's own choice, so it follows the default again.
    public func setAlertStyle(_ style: PluginAlertStyle?, forPodId podId: String) {
        if let style {
            podAlertStyles[podId] = style
        } else {
            podAlertStyles.removeValue(forKey: podId)
        }
        scheduleSavePersistentState()
    }

    public func resolvedAlertSound(forPodId podId: String) -> ToastNotificationSound {
        podAlertSounds[podId] ?? toastNotificationSound
    }

    /// `nil` removes the pod's override, so it follows the default again.
    public func setAlertSound(_ sound: ToastNotificationSound?, forPodId podId: String) {
        if let sound {
            podAlertSounds[podId] = sound
        } else {
            podAlertSounds.removeValue(forKey: podId)
        }
        scheduleSavePersistentState()
    }

    /// Delivers alerts that became active since the previous tick.
    ///
    /// Event-driven alerts (an AI answer, a finished shell command) and
    /// sustained conditions (a breached vitals metric, an imminent calendar
    /// event) take the same path. Sustained danger alerts once; acknowledgment
    /// or the condition ending clears the receipt so a later re-entry alerts
    /// again.
    public func evaluateAlertDeliveries(now: Date = Date()) {
        refreshLiveVitalsBreaches()
        if isAlertAcknowledged(id: "vitals")
            || acknowledgedAlertIds.contains(where: { $0.hasPrefix("vitals-") }) {
            clearExpiredAcknowledgment()
        }

        let events = currentAlertEvents(now: now)
        let activeIDs = Set(events.map { $0.id })

        for event in events where !announcedAlertIds.contains(event.id) {
            deliverAlert(
                forPodId: event.podId,
                id: event.id,
                message: event.message,
                icon: event.icon,
                now: now
            )
        }

        notifiedToastEventIds.subtract(announcedAlertIds.subtracting(activeIDs))
        announcedAlertIds = activeIDs
    }

    /// Marks everything already active at launch as seen without delivering.
    ///
    /// A sustained condition such as low battery or an ongoing meeting is not
    /// a new edge just because the process started while it was true.
    public func primeAlertDeliveries(now: Date = Date()) {
        let activeIDs = Set(currentAlertEvents(now: now).map { $0.id })
        announcedAlertIds.formUnion(activeIDs)
        notifiedToastEventIds.formUnion(activeIDs)
    }

    private func isAlertSourceMounted(_ podId: String) -> Bool {
        pods.contains { $0.id == podId && $0.isEnabled }
    }

    private func currentAlertEvents(now: Date) -> [(podId: String, id: String, message: String, icon: String?)] {
        var events: [(podId: String, id: String, message: String, icon: String?)] = []

        for podId in activePluginAlertIds
        where isAlertSourceMounted(podId) && !isAlertAcknowledged(id: podId) {
            events.append((
                podId: podId,
                id: podId,
                message: activePluginAlerts[podId]?.title ?? "alert.message.generic".localized,
                icon: pods.first(where: { $0.id == podId })?.systemIcon
            ))
        }

        if isAlertSourceMounted("calendar") {
            for event in calendarAlertEvents(now: now) {
                events.append((
                    podId: "calendar",
                    id: event.id,
                    message: event.alertMessage(now: now),
                    icon: "calendar"
                ))
            }
        }

        if isAlertSourceMounted("vitals") {
            for breach in vitalsAlertBreaches() {
                events.append((
                    podId: "vitals",
                    id: breach.id,
                    message: breach.message,
                    icon: "bolt"
                ))
            }
        }

        var seen: Set<String> = []
        return events.filter { seen.insert($0.id).inserted }
    }

    private func calendarAlertEvents(now: Date) -> [CalendarEventItem] {
        _calendarEvents.filter { event in
            let isActive = (now >= event.startTime && now <= event.endTime)
                || event.isImminent(leadTime: calendarAlertLeadTime, now: now)
            return isActive && !isAlertAcknowledged(id: event.id)
        }
    }

    /// Every danger-level vitals metric, in the same order the rail shows them,
    /// before any acknowledgment is applied. `clearExpiredAcknowledgment` needs
    /// the raw set: an acknowledged breach is exactly the one whose end has to
    /// be observed so its receipt can be dropped.
    private func vitalsRawBreaches() -> [(id: String, message: String)] {
        if let metrics = _vitalsMetricsOverride {
            return computeVitalsBreaches(
                metrics: metrics,
                enabled: Set(_vitalsEnabledMetrics),
                thresholds: _vitalsThresholds,
                batteryAlertConfig: _vitalsBatteryAlertConfig
            )
        }
        return liveVitalsBreaches
    }

    func refreshLiveVitalsBreaches() {
        let metrics = _vitalsMetricsOverride ?? HardwareVitalsService.shared.metrics
        let breaches = computeVitalsBreaches(
            metrics: metrics,
            enabled: Set(_vitalsEnabledMetrics),
            thresholds: _vitalsThresholds,
            batteryAlertConfig: _vitalsBatteryAlertConfig
        )
        guard !liveVitalsBreaches.elementsEqual(breaches, by: { $0.id == $1.id && $0.message == $1.message }) else {
            return
        }
        alerts.liveVitalsBreaches = breaches
    }

    private func computeVitalsBreaches(
        metrics: HardwareVitalsInfo,
        enabled: Set<VitalsMetricType>,
        thresholds: VitalsColorThresholds,
        batteryAlertConfig: BatteryChargeAlertConfig
    ) -> [(id: String, message: String)] {
        var breaches: [(id: String, message: String)] = []

        func add(_ id: String, _ message: String) {
            breaches.append((id: id, message: message))
        }

        if enabled.contains(.cpu), metrics.cpuUsage > thresholds.cpuDanger {
            add("vitals-cpu", String(format: "vitals.barCpuLabel".localized, Int(metrics.cpuUsage * 100)))
        }
        if enabled.contains(.gpu), metrics.gpuUsage > thresholds.gpuDanger {
            add("vitals-gpu", String(format: "vitals.pill.gpu".localized, Int(metrics.gpuUsage * 100)))
        }
        if enabled.contains(.ram), metrics.memoryUsage > thresholds.ramDanger {
            add("vitals-ram", String(format: "vitals.barRamLabel".localized, Int(metrics.memoryUsage * 100)))
        }
        if enabled.contains(.power) {
            let battery = Double(metrics.batteryLevel) / 100.0
            if !metrics.isCharging && battery <= thresholds.batteryLow / 2.0 {
                add("vitals-power", String(format: "vitals.pill.power".localized, metrics.batteryLevel))
            }
        }
        if let batteryBreach = BatteryThresholdEvaluator.breach(
            level: metrics.batteryLevel,
            isCharging: metrics.isCharging,
            hasBattery: metrics.batteryIsPresent,
            config: batteryAlertConfig
        ) {
            switch batteryBreach {
            case .upperReached(let level):
                add(
                    "vitals-battery-upper",
                    String(format: "vitals.power.alert.upperReached".localized, level)
                )
            case .lowerReached(let level):
                add(
                    "vitals-battery-lower",
                    String(format: "vitals.power.alert.lowerReached".localized, level)
                )
            }
        }
        if enabled.contains(.disk), metrics.diskTotalGB > 0 {
            let usedRatio = (metrics.diskTotalGB - metrics.diskFreeGB) / metrics.diskTotalGB
            if usedRatio > thresholds.diskDanger {
                add("vitals-disk", String(format: "vitals.pill.disk".localized, Int(usedRatio * 100)))
            }
        }
        if enabled.contains(.network) {
            let totalMB = (metrics.networkDownSpeed + metrics.networkUpSpeed) / 1_048_576.0
            if totalMB > thresholds.networkDangerMB {
                add("vitals-network", String(
                    format: "vitals.pill.network".localized,
                    String(format: "%.1f", totalMB)
                ))
            }
        }

        return breaches
    }

    /// The breaches the person has not silenced yet.
    private func vitalsAlertBreaches() -> [(id: String, message: String)] {
        vitalsRawBreaches().filter { !isAlertAcknowledged(id: $0.id) }
    }

    /// Drops acknowledgments whose condition has ended.
    ///
    /// Acknowledging a metric lasts as long as that metric's breach, not for the
    /// whole session: the receipt is removed the moment the metric stops
    /// breaching, so the next breach of the same metric alerts again.
    private func clearExpiredAcknowledgment() {
        let breached = Set(vitalsRawBreaches().map(\.id))
        let staleMetricIDs = acknowledgedAlertIds.filter {
            $0.hasPrefix("vitals-") && !breached.contains($0)
        }
        for id in staleMetricIDs {
            acknowledgedAlertIds.remove(id)
            notifiedToastEventIds.remove(id)
        }
    }

}
