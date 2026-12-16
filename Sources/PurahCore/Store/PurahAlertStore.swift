// Sources/PurahCore/Store/PurahAlertStore.swift
import Foundation
import Observation

public enum PurahPluginAlertSeverity: String, Codable, Sendable, Equatable, CaseIterable {
    case info
    case warning
    case critical

    public static func parse(_ raw: String?) -> PurahPluginAlertSeverity {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return .warning
        }
        switch normalized {
        case "info", "low", "notice":
            return .info
        case "critical", "error", "danger", "high":
            return .critical
        default:
            return .warning
        }
    }
}

public struct PurahPluginAlertRecord: Codable, Sendable, Equatable {
    public let pluginId: String
    public let title: String
    public let severity: PurahPluginAlertSeverity
    public let updatedAt: Date

    public init(
        pluginId: String,
        title: String,
        severity: PurahPluginAlertSeverity = .warning,
        updatedAt: Date = Date()
    ) {
        self.pluginId = pluginId
        self.title = title
        self.severity = severity
        self.updatedAt = updatedAt
    }
}

/// Focused `@Observable` collaborator owning attention-alert configuration,
/// live breach state, acknowledgment receipts, quiet hours, and sensory
/// feedback preferences.
///
/// Extracted from `PurahWorkspaceStore` so alert ticks and settings edits do
/// not bloat or collide with the core rail workspace store.
@Observable
@MainActor
public final class PurahAlertStore {
    /// Legacy persisted style, read only while migrating older defaults.
    /// Rendering resolves `alertStyleOverride` plus each plugin's declaration.
    public var alertStyle: PluginAlertStyle = .breathingBeacon
    /// `nil` follows each plugin's declared edge voice.
    public var alertStyleOverride: PluginAlertStyle? = nil
    public var isAlertMasterEnabled: Bool = true
    public var alertChannels: Set<AlertChannel> = Set(AlertChannel.allCases)

    /// Per-pod channel choices. A missing key means every channel is allowed.
    public var podAlertChannels: [String: Set<AlertChannel>] = [:]

    /// Per-pod edge style. A missing key means "follow the default" — the
    /// global override, or the style the plugin itself declares.
    public var podAlertStyles: [String: PluginAlertStyle] = [:]

    /// Per-pod sound overrides. A missing key follows the default sound.
    public var podAlertSounds: [String: ToastNotificationSound] = [:]

    /// Pods whose alerts the person silenced individually.
    ///
    /// The master switch still wins: this set only records per-pod
    /// choices, so turning alerts off globally and back on restores them.
    public var disabledAlertPodIds: Set<String> = []

    public var activePluginAlertIds: Set<String> = []
    public var activePluginAlerts: [String: PurahPluginAlertRecord] = [:]
    public var acknowledgedAlertIds: Set<String> = []
    public var notifiedToastEventIds: Set<String> = []
    public var announcedAlertIds: Set<String> = []

    /// The live vitals breach list is cached because it feeds `isPodAlerting`
    /// from every rail render. Assigning only on an actual change keeps a 1Hz
    /// monitor tick from invalidating every view that reads the store.
    public internal(set) var liveVitalsBreaches: [(id: String, message: String)] = []

    /// Backing storage for `quietHours` so the persistence loader can restore
    /// it without tripping a save observer.
    package var _quietHours: QuietHours = QuietHours()

    // Sensory feedback settings
    public var toastNotificationSound: ToastNotificationSound = .glass
    public var isTrackpadHapticsEnabled: Bool = true
    public var isDrawerPopHapticEnabled: Bool = true
    public var isControlHapticEnabled: Bool = true

    public init() {}
}
