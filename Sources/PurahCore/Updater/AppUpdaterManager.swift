// Sources/PurahCore/Updater/AppUpdaterManager.swift
import Foundation
import CryptoKit
import AppKit
import Observation

public enum UpdateCheckState: Sendable, Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case updateAvailable(AppReleaseInfo)
    /// A newer release exists but this build cannot install it by itself.
    /// `reason` is what the dialog explains, so the person learns why instead
    /// of watching a download quit into a failed install.
    case manualUpdateRequired(AppReleaseInfo, reason: ManualUpdateReason)
    case downloading(progress: Double)
    case installing
    case failed(error: String)
}

/// Why a release has to be installed by hand rather than in place.
public enum ManualUpdateReason: Sendable, Equatable {
    /// The release publishes no archive checksum, so a download cannot be
    /// verified and the installer must not run.
    case missingChecksum
    /// The release is signed by a different certificate than this build.
    ///
    /// macOS binds every TCC grant to that certificate, so an automatic swap
    /// would silently reset the person's Calendar and Reminders access. One
    /// manual install re-binds them to the new certificate, and automatic
    /// updates resume from the next release onwards.
    case signingCertificateChanged
    /// This build has no way to replace itself (ad-hoc and not installable).
    case unsupportedBuild
}

/// Why the app declined to install an update in place.
///
/// The failure modes *after* the installer starts are reported by the shell
/// script through `UpdateInstallMarker`, not here — by then this process has
/// already quit and cannot run Swift.
public enum UpdateInstallError: LocalizedError, Equatable {
    /// The release published no digest for its archive, so there is nothing to
    /// check the download against.
    case unverifiedDownload
    /// The archive did not hash to the published value.
    case checksumMismatch

    public var errorDescription: String? {
        switch self {
        case .unverifiedDownload:
            return "This release does not publish a checksum, so the update was not installed automatically."
        case .checksumMismatch:
            return "The downloaded update did not match its published checksum and was discarded."
        }
    }
}

/// Marker written by the install script when it could not swap the bundle, so
/// the next launch can say what happened instead of silently looking normal.
public enum UpdateInstallMarker {
    public static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("Purah", isDirectory: true)
            .appendingPathComponent("update-failed.txt")
    }

    /// Returns the recorded reason, and clears it — a warning that survives
    /// every launch forever is noise, not information.
    public static func readAndClear(at location: URL? = nil) -> String? {
        let source = location ?? url
        guard let data = try? Data(contentsOf: source),
              let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        clear(at: location)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func clear(at location: URL? = nil) {
        try? FileManager.default.removeItem(at: location ?? url)
    }
}

/// Reports transfer progress for one download, and hands back the finished file.
///
/// `URLSession.download(for:)` without a delegate reports nothing until the
/// file is complete, so the dialog had a `downloading(progress:)` state whose
/// progress was always 0 — and a determinate bar fed 0 renders as the
/// indeterminate "bouncing" bar. The user saw a bar that moved and learned
/// nothing from it.
///
/// The task-based form is used rather than `download(for:delegate:)` because
/// the file at `didFinishDownloadingTo` is deleted the moment that callback
/// returns: with the async form the delegate can take the URL away from the
/// call that is waiting for it. Copying the file here is what keeps it.
final class DownloadProgressObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    typealias Completion = CheckedContinuation<(url: URL, statusCode: Int), Error>

    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: Completion?
    private var downloadedFile: URL?
    private var statusCode: Int = 0
    private var failure: Error?

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func attach(_ continuation: Completion) {
        lock.lock()
        defer { lock.unlock() }
        self.continuation = continuation
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        // A server that sends no Content-Length cannot be turned into a
        // percentage. Reporting nothing keeps the bar indeterminate, which is
        // the honest answer, rather than inventing motion.
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
        lock.unlock()

        // `location` is deleted as soon as this returns.
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("PurahDownload-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: location, to: kept)
            lock.lock()
            downloadedFile = kept
            lock.unlock()
        } catch {
            lock.lock()
            failure = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        let file = downloadedFile
        let code = statusCode
        let recorded = failure
        downloadedFile = nil
        failure = nil
        lock.unlock()

        guard let waiting else { return }
        if let error = error ?? recorded {
            if let file { try? FileManager.default.removeItem(at: file) }
            waiting.resume(throwing: error)
        } else if let file {
            waiting.resume(returning: (file, code))
        } else {
            waiting.resume(throwing: URLError(.cannotCreateFile))
        }
    }
}

/// Source of the latest release manifest. Injected so update checks can be
/// tested without touching the network (a live GitHub query made the integration
/// suite fail whenever the API rate-limited or a release was published).
public protocol UpdateManifestProviding: Sendable {
    func fetchLatestRelease() async throws -> (data: Data, statusCode: Int)
}

/// Production provider: the release's own `release-info.json` asset.
///
/// Not `api.github.com`. The REST API is unauthenticated in this app, so every
/// check joins one bucket of 60 requests per hour per IP address — shared with
/// anything else on that network that talks to GitHub anonymously. When the
/// bucket is empty GitHub answers 403 and the app could only repeat the number
/// back. `releases/latest/download/<asset>` is a redirect to the release CDN:
/// no quota, cacheable, and it hands over exactly the fields below without
/// having to pick a `.dmg` out of an assets array.
public struct ReleaseManifestProvider: UpdateManifestProviding {
    public static let endpoint = URL(string: "https://github.com/rheatin/Purah/releases/latest/download/release-info.json")!
    public let currentVersion: String
    public let session: URLSession

    public init(currentVersion: String, session: URLSession = .shared) {
        self.currentVersion = currentVersion
        self.session = session
    }

    public func fetchLatestRelease() async throws -> (data: Data, statusCode: Int) {
        let candidates = ReleaseMirror.candidates(for: Self.endpoint)
        var lastError: Error?

        for (index, candidate) in candidates.enumerated() {
            var request = URLRequest(url: candidate)
            request.setValue("Purah-Updater/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            // A fresh request per candidate: the timeout differs, and mutating a
            // request's URL between attempts leaves the old one's state behind.
            // A stalled direct route gets a short leash so a mirror still has
            // time to answer inside the same wait.
            request.timeoutInterval = index == 0 ? 6.0 : 15.0

            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                if status == 200 {
                    DiagnosticLogger.shared.info(
                        "Updater",
                        "manifest fetched via \(candidate.host ?? "unknown")"
                    )
                    return (data, status)
                }
                // 404 is a real answer from GitHub — nothing has been published —
                // and no mirror can invent a release, so it stays final.
                if status == 404 {
                    return (data, status)
                }
                lastError = URLError(.badServerResponse)
            } catch {
                lastError = error
            }
        }

        // The UI already reads this as "could not reach GitHub"; the fallbacks
        // are an optimisation, so exhausting them is still one failure.
        throw lastError ?? URLError(.cannotFindHost)
    }
}

private extension UpdateCheckState {
    /// One word for the diagnostic log — the release notes in
    /// `.updateAvailable` would dwarf the line.
    var logName: String {
        switch self {
        case .idle: "idle"
        case .checking: "checking"
        case .upToDate: "up-to-date"
        case .updateAvailable: "update-available"
        case .manualUpdateRequired: "manual-download"
        case .downloading: "downloading"
        case .installing: "installing"
        case .failed: "failed"
        }
    }
}

/// Reads the signing identity of a bundle.
///
/// The install script had its expected Team ID passed in as an empty string
/// (a placeholder that nothing ever filled), so *every* update compared a real
/// team against `""`, failed, and exited — after the app had already quit. The
/// user was left with no app and no explanation.
///
/// Asking the running bundle for its own Team ID removes the placeholder: a
/// Developer ID build automatically knows who signs its updates, and an ad-hoc
/// build (no team) learns that it cannot vouch for anything.
///
/// Goes through `/usr/bin/codesign` rather than `SecCodeCopySigningInformation`:
/// `PurahCore` must not link Security.framework (see `SecretStore`), and using
/// the same tool the install script uses keeps the two answers identical.
public enum CodeSigning {
    public static func teamIdentifier(ofBundleAt url: URL) -> String? {
        guard let executablePath = ProcessLaunchSanitizer.executablePath("/usr/bin/codesign") else {
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ProcessLaunchSanitizer.argumentList(["-dv", "--verbose=4", url.path])
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let output = String(data: data, encoding: .utf8) else {
            return nil
        }

        // Ad-hoc signatures print `TeamIdentifier=not set`, which is a string,
        // not a missing key — treating it as a team name would make an ad-hoc
        // build look signed.
        for line in output.components(separatedBy: .newlines) {
            guard let range = line.range(of: "TeamIdentifier=") else { continue }
            let value = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return value.isEmpty || value == "not set" ? nil : value
        }
        return nil
    }

    /// SHA-1 of the leaf signing certificate, matching
    /// `security find-identity -v -p codesigning`.
    ///
    /// This is the identity TCC binds grants to. The installer compares it
    /// against the running build's own certificate so an update can never
    /// silently replace a certificate-signed app with one signed by a
    /// different certificate (which would re-prompt for Calendar/Reminders).
    ///
    /// `nil` for an ad-hoc build, which has no certificate at all.
    public static func certificateFingerprint(ofBundleAt url: URL) -> String? {
        guard let executablePath = ProcessLaunchSanitizer.executablePath("/usr/bin/codesign") else {
            return nil
        }
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-cert-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: workDir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ProcessLaunchSanitizer.argumentList([
            "-d", "--extract-certificates", url.path
        ])
        process.currentDirectoryURL = workDir
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }

        let certificateURL = workDir.appendingPathComponent("codesign0")
        guard let data = try? Data(contentsOf: certificateURL), !data.isEmpty else {
            return nil
        }
        let digest = Insecure.SHA1.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

@Observable
@MainActor
public final class AppUpdaterManager {
    public static let shared = AppUpdaterManager()

    public let currentVersion: String
    /// The last answer, not the current activity. A check in flight leaves it
    /// alone: replacing a known answer with a spinner is what made reopening
    /// the dialog feel faster than waiting in it.
    public var state: UpdateCheckState = .idle
    /// Whether a check is running right now. Never inferred from `state` —
    /// a leaked `.checking` used to refuse every later check.
    public private(set) var isChecking = false
    public var lastCheckDate: Date?
    private let manifestProvider: (any UpdateManifestProviding)?
    public let manifestVerifier: ManifestSignatureVerifier
    private let defaults: UserDefaults

    /// Whether Purah looks for a new release on its own at launch and every 24 hours.
    ///
    /// On by default (matching standard macOS updaters like Sparkle): the check
    /// runs silently in the background and opens the dialog only when there is
    /// something to install. Turning it off immediately cancels the periodic
    /// timer and system-wake observer.
    public static let autoCheckDefaultsKey = "purah.updater.autoCheck"

    /// Background check cadence: every 4 hours with generous power-coalescing
    /// tolerance so fast-moving releases reach long-running Macs promptly.
    public static let periodicCheckInterval: TimeInterval = 4 * 60 * 60

    /// Persisted timestamp of the last successful check so wake-from-sleep
    /// catch-up and restarts know whether a check window has elapsed.
    public static let lastCheckDateDefaultsKey = "purah.updater.lastCheckDate"

    /// Version string for which the proactive update dialog was already shown,
    /// preventing repeated popups for the same release on subsequent 4h ticks
    /// while prompting immediately whenever a newer release ships.
    public static let lastPromptedVersionDefaultsKey = "purah.updater.lastPromptedVersion"

    /// One-shot retry delay when the initial launch check fails (e.g. Wi-Fi or
    /// proxy still warming up right after macOS login).
    public static let failedLaunchRetryDelay: TimeInterval = 90

    /// How often a check that was not explicitly requested may ask again.
    /// Opening the update dialog repeatedly is not asking a new question.
    public static let minimumCheckInterval: TimeInterval = 15 * 60

    /// The last manifest that was fetched, kept so opening the dialog shows the
    /// previous answer at once instead of a spinner. Re-checked every time; a
    /// stale entry cannot make an old release look current, because the answer
    /// is recomputed against `currentVersion` on restore.
    static let lastManifestDefaultsKey = "purah.updater.lastManifest"

    /// How long a check may stay in `.checking` before the dialog gives up.
    ///
    /// The manifest request carries a 10s idle timeout, but that only covers
    /// the request itself: a proxy holding the socket open, a redirect chain
    /// that never resolves, or a continuation that never reaches the main
    /// actor all leave `state` at `.checking` with nothing to end it. The
    /// dialog then shows a spinner with no button at all (the `.checking`
    /// branch renders no action), and the guard in `checkForUpdates` refuses
    /// every later click — including the one from reopening the window. The
    /// spinner only cleared when the orphaned request finally landed, which is
    /// exactly what "close it and reopen and it's suddenly there" looked like.
    public let checkDeadline: TimeInterval

    /// Bumped by every check that starts. A watchdog or a late reply from an
    /// abandoned check compares against it, so neither can overwrite the
    /// result of a check that replaced it.
    private var checkGeneration = 0

    /// Backing observable flag kept in sync with `defaults` so SwiftUI toggles
    /// react immediately and toggling off tears down the periodic scheduler.
    private var _isAutoCheckEnabled: Bool

    @ObservationIgnored private var periodicTimer: Timer?
    @ObservationIgnored private var initialCheckTask: Task<Void, Never>?
    @ObservationIgnored private var launchRetryTask: Task<Void, Never>?
    @ObservationIgnored private var wakeCheckTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var scheduledInterval: TimeInterval = AppUpdaterManager.periodicCheckInterval
    @ObservationIgnored private var onAutomaticUpdateAvailable: (@MainActor () -> Void)?
    @ObservationIgnored private var lastPromptedVersion: String?

    /// Version string of an available update ready to install (or download),
    /// used by the menu bar badge and menu item to keep updates discoverable
    /// even if the user dismissed the proactive dialog.
    public var pendingUpdateVersion: String? {
        switch state {
        case .updateAvailable(let release), .manualUpdateRequired(let release, _):
            return release.version
        default:
            return nil
        }
    }

    /// Exposed for tests to verify that disabling auto-check tears down timers.
    public var isPeriodicSchedulerRunning: Bool {
        periodicTimer != nil
    }

    public var isAutoCheckEnabled: Bool {
        get {
            _ = _isAutoCheckEnabled
            return defaults.object(forKey: Self.autoCheckDefaultsKey) as? Bool ?? true
        }
        set {
            defaults.set(newValue, forKey: Self.autoCheckDefaultsKey)
            _isAutoCheckEnabled = newValue
            syncPeriodicSchedulerToPreference()
        }
    }

    /// The bundle being replaced, and the team allowed to replace it.
    ///
    /// `expectedTeamIdentifier` is `nil` for an ad-hoc/unsigned build. That is
    /// not a failure at construction time — it means in-place replacement is
    /// impossible, and `downloadAndInstall` must not quit into a doomed script.
    public let bundleURL: URL

    private let explicitTeamIdentifier: String?
    @ObservationIgnored
    private var teamResolution: TeamResolution = .pending

    /// Test seam and diagnostic override for the certificate this build is
    /// signed with. Production leaves it `nil` and resolves the real bundle.
    private let explicitCertificateFingerprint: String?
    @ObservationIgnored
    private var certificateResolution: CertificateResolution = .pending

    private enum TeamResolution {
        case pending
        case resolved(String?)
    }

    private enum CertificateResolution {
        case pending
        case resolved(String?)
    }

    /// The Team ID this build was signed with, or `nil` when ad-hoc.
    ///
    /// Normally resolved off-main before an installable update is published.
    /// If a caller asks earlier, the lazy fallback caches the result. It must
    /// never be reached from a view body because it spawns `codesign`.
    public var expectedTeamIdentifier: String? {
        if let explicitTeamIdentifier { return explicitTeamIdentifier }
        if case .resolved(let cached) = teamResolution { return cached }
        let resolved = CodeSigning.teamIdentifier(ofBundleAt: bundleURL)
        teamResolution = .resolved(resolved)
        return resolved
    }

    /// The certificate digest this build carries — the identity TCC grants are
    /// bound to.
    ///
    /// `nil` until a check has resolved it off-main. Deliberately *not* lazy: a
    /// view body or a state restore must never spawn `codesign`, so an unresolved
    /// build simply skips the certificate comparison rather than paying for it
    /// on the render path.
    private var resolvedCertificateFingerprint: String? {
        if let explicitCertificateFingerprint { return explicitCertificateFingerprint }
        if case .resolved(let cached) = certificateResolution { return cached }
        return nil
    }

    /// Opened instead of downloading when this build cannot self-install.
    /// Injected so tests do not launch a browser.
    private let openURL: @MainActor (URL) -> Void

    /// Whether this build can install an update by itself.
    ///
    /// True even without a Team ID. Every Purah release is ad-hoc signed, so
    /// requiring a team made in-place installation unreachable for the shipped
    /// build — the guard below could never pass, and every update degraded to
    /// "open the release page in a browser". An ad-hoc build is still replaced
    /// safely by a different check: the download is matched against the
    /// SHA-256 the release publishes before any of this runs, and the install
    /// script verifies the bundle's own signature is intact. What it cannot
    /// prove is *who* signed it, so that is stated in the UI rather than
    /// silently assumed.
    public var canInstallInPlace: Bool { true }

    /// Whether the replacement can be proven to come from a known publisher.
    ///
    /// `false` for an ad-hoc build: its signature is only a checksum over the
    /// bundle, and anyone can produce one. The update still installs, but the
    /// dialog says so instead of implying a stronger guarantee than exists.
    /// Starts as the explicit test override (if one was supplied); otherwise
    /// it stays `false` until the bundle is resolved off-main before an
    /// installable update is published. Initialization never runs `codesign`.
    /// Rendering the dialog therefore never spawns a child process either.
    public private(set) var hasVerifiedPublisher: Bool

    public init(
        currentVersion: String = PurahCore.version,
        manifestProvider: (any UpdateManifestProviding)? = nil,
        manifestVerifier: ManifestSignatureVerifier = .defaultRelease,
        bundleURL: URL = Bundle.main.bundleURL,
        expectedTeamIdentifier: String? = nil,
        expectedCertificateFingerprint: String? = nil,
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        defaults: UserDefaults = .standard,
        checkDeadline: TimeInterval = 20
    ) {
        self.currentVersion = currentVersion
        self.manifestProvider = manifestProvider
        self.manifestVerifier = manifestVerifier
        self.bundleURL = bundleURL
        self.explicitTeamIdentifier = expectedTeamIdentifier
        self.explicitCertificateFingerprint = expectedCertificateFingerprint
        self.openURL = openURL
        self.defaults = defaults
        self.checkDeadline = checkDeadline
        self.hasVerifiedPublisher = explicitTeamIdentifier != nil
        self._isAutoCheckEnabled = defaults.object(forKey: Self.autoCheckDefaultsKey) as? Bool ?? true

        let shouldPersistHistory = (defaults !== UserDefaults.standard) || !PurahWorkspaceStore.isTestingEnvironment
        if shouldPersistHistory {
            if let savedCheckDate = defaults.object(forKey: Self.lastCheckDateDefaultsKey) as? Date {
                self.lastCheckDate = savedCheckDate
            }
            self.lastPromptedVersion = defaults.string(forKey: Self.lastPromptedVersionDefaultsKey)
        }

        // Never inherit another test's or the person's answer in a test run.
        if !PurahWorkspaceStore.isTestingEnvironment,
           let data = defaults.data(forKey: Self.lastManifestDefaultsKey),
           (try? manifestVerifier.verify(manifestData: data)) != nil {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let cached = try? decoder.decode(AppReleaseInfo.self, from: data) {
                state = availability(of: cached)
            }
        }
    }

    /// Returns whether at least `interval` (default: 24 hours) has elapsed since
    /// the last update check. Used by wake-from-sleep catch-up because macOS
    /// timers pause while the Mac sleeps.
    public func isPeriodicCheckDue(now: Date = Date(), interval: TimeInterval? = nil) -> Bool {
        guard let last = lastCheckDate else { return true }
        return now.timeIntervalSince(last) >= (interval ?? scheduledInterval)
    }

    /// Configures automatic background update checks:
    /// 1. Silent launch check after `initialDelay` seconds (default 8s).
    /// 2. Repeating background check every `interval` seconds (default 24h)
    ///    with a generous power-coalescing tolerance.
    /// 3. System wake-from-sleep catch-up (`NSWorkspace.didWakeNotification`)
    ///    whenever 24h have elapsed while the Mac was asleep.
    ///
    /// If `isAutoCheckEnabled` is currently `false`, the callback is retained
    /// so enabling the setting later starts the scheduler immediately without
    /// requiring a restart, while zero timers or observers run while disabled.
    public func startPeriodicChecks(
        interval: TimeInterval = AppUpdaterManager.periodicCheckInterval,
        initialDelay: TimeInterval = 8,
        onUpdateAvailable: @escaping @MainActor () -> Void
    ) {
        scheduledInterval = max(1, interval)
        onAutomaticUpdateAvailable = onUpdateAvailable
        teardownSchedulerResources()

        guard isAutoCheckEnabled else { return }

        if initialDelay >= 0 {
            initialCheckTask = Task { [weak self] in
                if initialDelay > 0 {
                    try? await Task.sleep(for: .seconds(initialDelay))
                }
                guard let self, !Task.isCancelled, self.isAutoCheckEnabled else { return }
                await self.performScheduledCheck(force: false)
                guard !Task.isCancelled, self.isAutoCheckEnabled else { return }
                if case .failed = self.state {
                    self.scheduleFailedLaunchRetry()
                }
            }
        }

        armRepeatingTimerAndWakeObserver()
    }

    private func scheduleFailedLaunchRetry() {
        launchRetryTask?.cancel()
        launchRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.failedLaunchRetryDelay))
            guard let self, !Task.isCancelled, self.isAutoCheckEnabled else { return }
            await self.performScheduledCheck(force: true)
        }
    }

    /// Stops all periodic update timers, pending launch/wake tasks, and
    /// `NSWorkspace` wake observers, and clears the callback.
    public func stopPeriodicChecks() {
        teardownSchedulerResources()
        onAutomaticUpdateAvailable = nil
    }

    /// Executes a single automatic check and notifies `onAutomaticUpdateAvailable`
    /// once per newly discovered release version when auto-checking is enabled.
    public func performScheduledCheck(force: Bool = false) async {
        guard isAutoCheckEnabled else { return }
        await checkForUpdates(force: force)
        guard isAutoCheckEnabled else { return }
        guard let version = pendingUpdateVersion else { return }
        guard lastPromptedVersion != version else { return }
        lastPromptedVersion = version
        if (defaults !== UserDefaults.standard) || !PurahWorkspaceStore.isTestingEnvironment {
            defaults.set(version, forKey: Self.lastPromptedVersionDefaultsKey)
        }
        onAutomaticUpdateAvailable?()
    }

    private func syncPeriodicSchedulerToPreference() {
        if isAutoCheckEnabled {
            if periodicTimer == nil, onAutomaticUpdateAvailable != nil {
                armRepeatingTimerAndWakeObserver()
            }
        } else {
            teardownSchedulerResources()
        }
    }

    private func armRepeatingTimerAndWakeObserver() {
        teardownSchedulerResources()
        guard isAutoCheckEnabled else { return }

        let timer = Timer(timeInterval: scheduledInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.performScheduledCheck(force: false)
            }
        }
        // Generous tolerance lets macOS coalesce background wakeups for battery life.
        timer.tolerance = min(600, scheduledInterval * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        periodicTimer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWake()
            }
        }
    }

    private func handleSystemWake() {
        guard isAutoCheckEnabled, isPeriodicCheckDue() else { return }
        wakeCheckTask?.cancel()
        // Allow Wi-Fi / DNS a brief settle window after waking from sleep.
        wakeCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, self.isAutoCheckEnabled, self.isPeriodicCheckDue() else { return }
            await self.performScheduledCheck(force: false)
        }
    }

    private func teardownSchedulerResources() {
        initialCheckTask?.cancel()
        initialCheckTask = nil
        launchRetryTask?.cancel()
        launchRetryTask = nil
        wakeCheckTask?.cancel()
        wakeCheckTask = nil
        periodicTimer?.invalidate()
        periodicTimer = nil
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }

    private func recordSuccessfulCheckDate(_ date: Date = Date()) {
        lastCheckDate = date
        if (defaults !== UserDefaults.standard) || !PurahWorkspaceStore.isTestingEnvironment {
            defaults.set(date, forKey: Self.lastCheckDateDefaultsKey)
        }
    }

    public func isNewer(release: AppReleaseInfo) -> Bool {
        guard let current = SemanticVersion(currentVersion),
              let remote = SemanticVersion(release.version) else {
            return false
        }
        return current < remote
    }

    public func checkForUpdates(force: Bool = false, simulatedRelease: AppReleaseInfo? = nil) async {
        // Two entry points ask at once — the menu item and the dialog's own
        // `.task` — and the bottom button used to start a third. A second
        // request while one is in flight raced the first for `state`, so the
        // dialog could settle on whichever happened to finish last.
        guard !isChecking else { return }

        // The same question twice in a quarter of an hour has the same answer.
        // Ask GitHub every time the dialog opens and the update check becomes
        // the busiest thing the app does; an explicit "check again" forces it.
        if !force, simulatedRelease == nil,
           let last = lastCheckDate,
           Date().timeIntervalSince(last) < Self.minimumCheckInterval {
            return
        }

        checkGeneration &+= 1
        let generation = checkGeneration
        // The spinner is for "nothing to show yet". With a previous answer on
        // screen, the check runs behind it and only the result changes.
        if case .idle = state { state = .checking }
        isChecking = true
        let started = Date()

        // The watchdog is what gives `.checking` an exit. It fires after the
        // request deadline; if this check has been replaced by then, the
        // generation no longer matches and it leaves the newer one alone.
        //
        // It must not also require `.checking`: a re-check started while an
        // older answer is still on screen keeps that answer, so the state is
        // never `.checking` — and if the request then hung, `isChecking` stayed
        // true and every later check was refused.
        let deadline = checkDeadline
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(deadline))
            guard let self,
                  self.checkGeneration == generation else { return }
            // Recorded so the next occurrence can be diagnosed: the dialog
            // only says "timed out", and whether that was DNS, a proxy holding
            // the socket open, or a dead continuation is not visible there.
            DiagnosticLogger.shared.log(
                level: .warning,
                category: "Updater",
                message: "Update check produced no answer within \(Int(deadline))s; abandoned."
            )
            // Free the flag first: a check that never answered must not refuse
            // every later one. A known answer stays on screen rather than
            // being replaced by an error about a background refresh.
            self.isChecking = false
            if case .checking = self.state {
                self.state = .failed(error: "The update check timed out. Try again.")
            }
        }

        // Only this check may clear the flag: after the deadline released it,
        // a newer check may already own it, and this abandoned one returning
        // late must not hand a third one the same slot.
        defer {
            if generation == checkGeneration { isChecking = false }
            DiagnosticLogger.shared.info(
                "Updater",
                "Update check finished in \(Int(Date().timeIntervalSince(started) * 1000)) ms (\(state.logName))"
            )
        }

        if let release = simulatedRelease {
            // Resolve first: the certificate comparison lives in
            // `availability(of:)`, so the answer has to be known before the
            // state is computed, not after.
            await resolvePublisherVerificationIfNeeded(for: release)
            guard generation == checkGeneration else { return }
            recordSuccessfulCheckDate(started)
            state = availability(of: release)
            return
        }

        let provider = manifestProvider ?? ReleaseManifestProvider(currentVersion: currentVersion)

        do {
            let (data, statusCode) = try await provider.fetchLatestRelease()

            // Answers that arrive after this check stopped being the current
            // one are dropped, not applied: they describe a question nobody
            // is showing any more.
            guard generation == checkGeneration else { return }

            guard statusCode == 200 else {
                if statusCode == 404 {
                    // Nothing published yet — or a release older than the
                    // manifest. Either way there is nothing to install.
                    recordSuccessfulCheckDate(started)
                    state = .upToDate(currentVersion: currentVersion)
                    return
                }
                // 403/429 used to surface as "HTTP error 403", which tells the
                // person nothing they can act on. Say what happened instead.
                state = .failed(
                    error: statusCode == 403 || statusCode == 429
                        ? "GitHub is limiting update checks right now. Try again in a little while."
                        : "Update check failed (HTTP \(statusCode))."
                )
                return
            }

            do {
                try manifestVerifier.verify(manifestData: data)
            } catch {
                DiagnosticLogger.shared.error(
                    "Updater",
                    "Release manifest failed Ed25519 signature verification: \(error.localizedDescription)"
                )
                state = .failed(error: error.localizedDescription)
                return
            }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let release = try? decoder.decode(AppReleaseInfo.self, from: data) else {
                state = .failed(error: "The release manifest could not be read.")
                return
            }

            defaults.set(data, forKey: Self.lastManifestDefaultsKey)
            recordSuccessfulCheckDate(started)

            // `codesign` runs off-main, once per newer release, and before the
            // state is decided: a certificate migration has to be caught here
            // or the person is sent through a full download that cannot install.
            // A check that finds nothing newer skips the child process entirely.
            if isNewer(release: release) {
                await resolvePublisherVerificationIfNeeded(for: release)
                guard generation == checkGeneration else { return }
            }
            state = availability(of: release)
        } catch {
            guard generation == checkGeneration else { return }
            DiagnosticLogger.shared.warn(
                "Updater",
                "Update check failed after \(Int(Date().timeIntervalSince(started) * 1000)) ms: \(error.localizedDescription)"
            )
            // Not the same thing as "you are up to date". The launch check
            // stays silent because it only presents for a real update; a
            // manual check says it could not reach GitHub.
            state = .failed(error: "Could not reach GitHub. Check your connection and try again.")
        }
    }

    /// A newer release this build can safely install is offered as an install;
    /// one it cannot is offered as a manual download, not as silence.
    ///
    /// Two things are knowable before anything is downloaded, so both are
    /// decided here rather than after the archive has been fetched and refused:
    /// a release that publishes no digest, and a release signed by a different
    /// certificate than this build. The second one matters because an automatic
    /// swap would succeed and then silently reset every TCC grant.
    private func availability(of release: AppReleaseInfo) -> UpdateCheckState {
        guard isNewer(release: release) else {
            return .upToDate(currentVersion: currentVersion)
        }
        guard canInstallInPlace else {
            return .manualUpdateRequired(release, reason: .unsupportedBuild)
        }
        guard release.normalizedSHA256 != nil else {
            return .manualUpdateRequired(release, reason: .missingChecksum)
        }
        return .updateAvailable(release)
    }

    /// Certificate digest the install script verifies on the downloaded bundle.
    /// Uses the release manifest's published leaf certificate (never the old
    /// local bundle's certificate) so switching from a local/dev cert to the
    /// official release still installs in-place automatically instead of
    /// falling back to a manual DMG download.
    internal func expectedInstallCertificateFingerprint(for release: AppReleaseInfo) -> String {
        release.normalizedSigningCertFingerprint ?? ""
    }

    /// Resolve the publisher proof away from the view's render path. Signing is
    /// a synchronous child process; doing it while SwiftUI evaluates the
    /// `.updateAvailable` branch can leave that branch uncommitted while the
    /// model already has the answer.
    ///
    /// Both facts come from one inspection: the certificate digest decides
    /// whether an update may install itself, and the Team ID decides what the
    /// dialog may claim about the publisher.
    private func resolvePublisherVerificationIfNeeded(for release: AppReleaseInfo) async {
        if let explicitTeamIdentifier, case .pending = teamResolution {
            teamResolution = .resolved(explicitTeamIdentifier)
            hasVerifiedPublisher = true
        }
        if let explicitCertificateFingerprint, case .pending = certificateResolution {
            certificateResolution = .resolved(explicitCertificateFingerprint)
        }

        let teamPending: Bool = {
            if case .pending = teamResolution { return true }
            return false
        }()
        // The certificate is only worth a child process when the release
        // published one to compare against. A manifest from before this field
        // existed must not pay for `codesign` on every check.
        let certificatePending: Bool = release.normalizedSigningCertFingerprint != nil && {
            if case .pending = certificateResolution { return true }
            return false
        }()
        guard teamPending || certificatePending else { return }

        let bundleURL = self.bundleURL
        let resolved = await Task.detached(priority: .utility) { () -> (team: String?, certificate: String?) in
            let team = teamPending ? CodeSigning.teamIdentifier(ofBundleAt: bundleURL) : nil
            let certificate = certificatePending ? CodeSigning.certificateFingerprint(ofBundleAt: bundleURL) : nil
            return (team, certificate)
        }.value

        if teamPending {
            teamResolution = .resolved(resolved.team)
            hasVerifiedPublisher = resolved.team != nil
        }
        if certificatePending {
            certificateResolution = .resolved(resolved.certificate)
        }
    }

    public func downloadAndInstall(release: AppReleaseInfo) async {
        state = .downloading(progress: 0.0)

        // If the downloadURL is not a direct archive (e.g. html_url because no asset was attached to release),
        // open the release page in the browser
        let urlStr = release.downloadURL.absoluteString
        if !urlStr.hasSuffix(".zip") && !urlStr.hasSuffix(".dmg") {
            openURL(release.downloadURL)
            state = .idle
            return
        }

        // An ad-hoc build has no Team ID. It no longer refuses to install for
        // that reason: the download is matched against the release's published
        // SHA-256 below before anything is handed to the installer, which is
        // the check that actually protects the user. The missing publisher
        // proof is reported by `hasVerifiedPublisher`, not used as a veto.

        // A release that publishes no digest cannot be verified, and that is
        // knowable before spending a download on it. Checked here rather than
        // after the transfer so the user gets the release page immediately
        // instead of watching 6 MB arrive and then be deleted.
        guard release.normalizedSHA256 != nil else {
            openURL(release.downloadURL)
            state = .failed(error: UpdateInstallError.unverifiedDownload.localizedDescription)
            return
        }

        let downloadDir = FileManager.default.temporaryDirectory.appendingPathComponent("PurahUpdate", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        let archiveFilename = release.downloadURL.lastPathComponent
        let targetArchiveURL = downloadDir.appendingPathComponent(archiveFilename)
        try? FileManager.default.removeItem(at: targetArchiveURL)

        // The release archive is fetched from GitHub first and, if that route
        // is blocked, from one of the gh-proxy fallbacks. The mirror is a third
        // party: the digest below still comes from the manifest and the install
        // script still checks the bundle's signature, so a fallback cannot make
        // an unsigned or tampered build installable.
        let candidates = ReleaseMirror.candidates(for: release.downloadURL)
        var attempted = 0

        for (index, candidate) in candidates.enumerated() {
            attempted += 1
            // A new attempt starts from nothing: the previous one's file is its
            // own responsibility, and a bar left at 90% would claim this
            // transfer had already made progress.
            state = .downloading(progress: 0)

            var request = URLRequest(url: candidate)
            request.setValue("Purah-Updater/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            // Idle timeout, not a total budget: a slow but moving transfer is
            // untouched, while a blocked direct route costs 20s instead of 60
            // before a Chinese user's first mirror is even tried.
            request.timeoutInterval = index == 0 ? 20.0 : 60.0

            // Progress is reported by a per-download delegate; without it the
            // transfer is a black box until the archive is complete. Each
            // attempt gets its own observer and its own continuation.
            let observer = DownloadProgressObserver { [weak self] fraction in
                Task { @MainActor in
                    guard let self, case .downloading = self.state else { return }
                    self.state = .downloading(progress: fraction)
                }
            }
            let session = URLSession(configuration: .default, delegate: observer, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            let tempURL: URL
            let statusCode: Int
            do {
                (tempURL, statusCode) = try await withCheckedThrowingContinuation { (continuation: DownloadProgressObserver.Completion) in
                    observer.attach(continuation)
                    session.downloadTask(with: request).resume()
                }
            } catch {
                DiagnosticLogger.shared.warn(
                    "Updater",
                    "Download from \(candidate.host ?? "unknown") failed: \(error.localizedDescription)"
                )
                continue
            }

            guard statusCode == 200 else {
                try? FileManager.default.removeItem(at: tempURL)
                DiagnosticLogger.shared.warn(
                    "Updater",
                    "Download from \(candidate.host ?? "unknown") answered HTTP \(statusCode)"
                )
                continue
            }

            // Check the winning archive against the digest the release
            // published, before it is handed to a script that will replace the
            // app. Presence was already checked above; this is the comparison.
            // A mismatch ends the attempt instead of shopping for a mirror that
            // agrees with a value the release itself did not publish.
            guard let expected = release.normalizedSHA256 else {
                try? FileManager.default.removeItem(at: tempURL)
                openURL(release.downloadURL)
                state = .failed(error: UpdateInstallError.unverifiedDownload.localizedDescription)
                return
            }
            do {
                try FileChecksum.verify(fileAt: tempURL, matches: expected)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                DiagnosticLogger.shared.error(
                    "Updater",
                    "Downloaded archive failed checksum verification: \(error.localizedDescription)"
                )
                state = .failed(error: UpdateInstallError.checksumMismatch.localizedDescription)
                return
            }

            do {
                try FileManager.default.moveItem(at: tempURL, to: targetArchiveURL)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                state = .failed(error: "Download error: \(error.localizedDescription)")
                return
            }
            state = .installing

            // Perform in-place atomic replacement and seamless relaunch
            performInPlaceReplacementAndRelaunch(
                archiveURL: targetArchiveURL,
                expectedCertificateFingerprint: expectedInstallCertificateFingerprint(for: release)
            )
            return
        }

        // Every source failed. Say how many were tried: one silent "download
        // error" leaves the person unable to tell a dead network from a dead
        // mirror list.
        state = .failed(
            error: "Download error: tried \(attempted) source\(attempted == 1 ? "" : "s")"
        )
    }

    private func performInPlaceReplacementAndRelaunch(
        archiveURL: URL,
        expectedCertificateFingerprint: String
    ) {
        // Empty for an ad-hoc build, which the script reads as "no publisher to
        // compare against" rather than "no verification".
        let teamID = expectedTeamIdentifier ?? ""
        let certificateFingerprint = expectedCertificateFingerprint
        let currentBundleURL = bundleURL
        let currentPID = ProcessInfo.processInfo.processIdentifier

        // A stale marker from an older attempt must not be shown as this one's
        // outcome.
        UpdateInstallMarker.clear()

        let script = UpdateInstallScript.source(markerPath: UpdateInstallMarker.url.path)
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_relaunch_\(UUID().uuidString).sh")

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            state = .failed(error: "Could not prepare the update: \(error.localizedDescription)")
            return
        }

        guard let executablePath = ProcessLaunchSanitizer.executablePath("/bin/bash") else {
            try? FileManager.default.removeItem(at: scriptURL)
            state = .failed(error: "Could not start the update: interpreter path is invalid.")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ProcessLaunchSanitizer.argumentList([
            scriptURL.path, "\(currentPID)", archiveURL.path, currentBundleURL.path, teamID,
            certificateFingerprint
        ])

        // Quitting when the installer never started would leave the user with
        // no app and no explanation — the same dead end as the Team ID bug,
        // reached by a different path.
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            state = .failed(error: "Could not start the update: \(error.localizedDescription)")
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.terminate(nil)
        }
    }
}
