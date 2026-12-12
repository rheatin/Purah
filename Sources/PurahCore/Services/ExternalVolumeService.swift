// Sources/PurahCore/Services/ExternalVolumeService.swift
import Foundation
import AppKit
import Observation

public struct ExternalVolumeItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let name: String
    public let availableBytes: Int64
    public let totalBytes: Int64

    public init(
        id: String,
        url: URL,
        name: String,
        availableBytes: Int64,
        totalBytes: Int64
    ) {
        self.id = id
        self.url = url
        self.name = name
        self.availableBytes = max(availableBytes, 0)
        self.totalBytes = max(totalBytes, 0)
    }

    public var usedBytes: Int64 {
        max(totalBytes - availableBytes, 0)
    }
}

/// Event-driven tracker for mounted ejectable/removable non-boot volumes.
///
/// Observes `NSWorkspace.didMountNotification` / `didUnmountNotification` with
/// zero polling timers.
@Observable
@MainActor
public final class ExternalVolumeService {
    public static let shared = ExternalVolumeService()

    public private(set) var volumes: [ExternalVolumeItem] = []
    public private(set) var ejectingIDs: Set<String> = []

    @ObservationIgnored private let volumeProvider: @Sendable () -> [ExternalVolumeItem]
    @ObservationIgnored private let ejectAction: @Sendable (URL) async throws -> Void
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []

    public init(
        volumeProvider: @escaping @Sendable () -> [ExternalVolumeItem] = ExternalVolumeService.scanMountedExternalVolumes,
        ejectAction: @escaping @Sendable (URL) async throws -> Void = ExternalVolumeService.liveEject(at:),
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.volumeProvider = volumeProvider
        self.ejectAction = ejectAction
        self.notificationCenter = notificationCenter
    }

    /// Pure classification rule for whether a mounted volume belongs in the
    /// external-volume eject strip.
    public nonisolated static func isExternalEjectableVolume(
        path: String,
        isRemovable: Bool,
        isEjectable: Bool,
        isInternal: Bool?
    ) -> Bool {
        guard !path.isEmpty,
              path != "/",
              !path.hasPrefix("/System/Volumes/") else {
            return false
        }
        return isEjectable || isRemovable || (isInternal == false)
    }

    public nonisolated static func scanMountedExternalVolumes() -> [ExternalVolumeItem] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }

        var items: [ExternalVolumeItem] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let path = url.path
            let isRemovable = values.volumeIsRemovable ?? false
            let isEjectable = values.volumeIsEjectable ?? false
            let isInternal = values.volumeIsInternal
            guard isExternalEjectableVolume(
                path: path,
                isRemovable: isRemovable,
                isEjectable: isEjectable,
                isInternal: isInternal
            ) else {
                continue
            }

            let name = values.volumeName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (name?.isEmpty == false) ? name! : url.lastPathComponent
            let available = Int64(values.volumeAvailableCapacity ?? 0)
            let total = Int64(values.volumeTotalCapacity ?? 0)
            items.append(ExternalVolumeItem(
                id: path,
                url: url,
                name: resolvedName,
                availableBytes: available,
                totalBytes: total
            ))
        }
        items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return items
    }

    public nonisolated static func liveEject(at url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        }.value
    }

    /// Starts event-driven mount/unmount observation and performs one initial scan.
    public func startObserving() {
        refresh()
        guard observerTokens.isEmpty else { return }
        let names: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification
        ]
        observerTokens = names.map { name in
            notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }
    }

    public func stopObserving() {
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    public func refresh() {
        volumes = volumeProvider()
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func eject(_ item: ExternalVolumeItem) async throws {
        guard !ejectingIDs.contains(item.id) else { return }
        ejectingIDs.insert(item.id)
        defer { ejectingIDs.remove(item.id) }
        try await ejectAction(item.url)
        refresh()
    }
}
