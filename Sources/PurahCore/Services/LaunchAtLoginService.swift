// Sources/PurahCore/Services/LaunchAtLoginService.swift
import Foundation
import ServiceManagement
import Observation

@Observable
@MainActor
public final class LaunchAtLoginService {
    public static let shared = LaunchAtLoginService()

    public private(set) var isEnabled: Bool = false
    public private(set) var statusDescription: String = ""

    /// Where the preference is stored and what actually registers the app.
    ///
    /// Both are injected so a test can assert the preference without
    /// registering the test runner as a login item, or writing the person's
    /// real `purah.launchAtLogin`.
    private let defaults: UserDefaults
    private let applyRegistration: (Bool) throws -> Void
    private let systemStatus: () -> SMAppService.Status

    private init() {
        self.defaults = .standard
        self.applyRegistration = Self.registerMainApp
        self.systemStatus = { SMAppService.mainApp.status }
        refresh()
    }

    /// A service with no connection to the real login item: `refresh()` answers
    /// from the injected defaults, and registering is the caller's closure.
    init(defaults: UserDefaults, applyRegistration: @escaping (Bool) throws -> Void) {
        self.defaults = defaults
        self.applyRegistration = applyRegistration
        self.systemStatus = { .notFound }
        refresh()
    }

    private static func registerMainApp(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    public func refresh() {
        let status = systemStatus()
        if status == .enabled {
            self.isEnabled = true
            self.statusDescription = "Enabled"
        } else if status == .notFound {
            self.isEnabled = defaults.bool(forKey: "purah.launchAtLogin")
            self.statusDescription = self.isEnabled ? "Enabled (UserDefaults)" : "Disabled (.notFound)"
        } else {
            self.isEnabled = false
            self.statusDescription = "Disabled"
        }
    }

    public func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "purah.launchAtLogin")
        do {
            try applyRegistration(enabled)
            self.isEnabled = enabled
            self.statusDescription = enabled ? "Registered" : "Unregistered"
        } catch {
            self.isEnabled = enabled
            self.statusDescription = "Status: \(error.localizedDescription)"
        }
    }
}
