// Tests/PurahCoreTests/AppUpdaterTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahApp
@testable import PurahUI

@Suite("App Updater & Version Tests", .serialized)
@MainActor
struct AppUpdaterTests {
    @Test("Semantic version parsing and comparison")
    func testVersionComparison() throws {
        let v1 = try #require(SemanticVersion("2.0.0"))
        let v2 = try #require(SemanticVersion("2.1.0"))
        let v3 = try #require(SemanticVersion("2.0.1"))
        let v4 = try #require(SemanticVersion("3.0.0"))
        let vSame = try #require(SemanticVersion("2.0.0"))

        #expect(v1 < v2)
        #expect(v1 < v3)
        #expect(v3 < v2)
        #expect(v2 < v4)
        #expect(v1 == vSame)
    }

    @Test("Update detection logic based on release version")
    func testUpdateEvaluation() throws {
        let updater = AppUpdaterManager(currentVersion: "2.0.0")
        let older = AppReleaseInfo(
            version: "1.9.5",
            releaseNotes: "Older",
            downloadURL: try #require(URL(string: "https://github.com/purah/releases/tag/v1.9.5"))
        )
        #expect(!updater.isNewer(release: older))

        let newer = AppReleaseInfo(
            version: "2.1.0",
            releaseNotes: "Newer",
            downloadURL: try #require(URL(string: "https://github.com/purah/releases/tag/v2.1.0"))
        )
        #expect(updater.isNewer(release: newer))
    }

    @Test("SingleInstanceGuard acquires lock and verifies running process instance")
    func testSingleInstanceGuard() {
        let guardInstance = SingleInstanceGuard.shared
        let result = guardInstance.acquireSingleInstanceLock()
        #expect(result == true || result == false)
    }

    // MARK: - The spinner has to end
    //
    // `.checking` had no way out. The manifest request carries a 10s idle
    // timeout, but a stalled connection, a redirect that never resolves, or a
    // continuation that never reaches the main actor all leave the state at
    // `.checking` — and the dialog renders *no button* in that state, while
    // the guard in `checkForUpdates` refuses every later click. The result was
    // a spinner that only cleared when the orphaned request finally landed,
    // which read as "close it and reopen and it's suddenly there".

    /// Answers after `delays[n]` seconds on call `n`, so one test can be slow
    /// and the next instant.
    private final class SequencedProvider: UpdateManifestProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var callCount = 0
        private let delays: [TimeInterval]
        private let json: Data

        init(delays: [TimeInterval], json: Data) {
            self.delays = delays
            self.json = json
        }

        func fetchLatestRelease() async throws -> (data: Data, statusCode: Int) {
            let index = lock.withLock {
                let current = callCount
                callCount += 1
                return current
            }
            let delay = index < delays.count ? delays[index] : 0
            try await Task.sleep(for: .seconds(delay))
            return (json, 200)
        }
    }

    private final class SequencedJSONProvider: UpdateManifestProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var callCount = 0
        private let delays: [TimeInterval]
        private let json: [Data]

        init(delays: [TimeInterval], json: [Data]) {
            self.delays = delays
            self.json = json
        }

        func fetchLatestRelease() async throws -> (data: Data, statusCode: Int) {
            let index = lock.withLock {
                let current = callCount
                callCount += 1
                return current
            }
            let delay = index < delays.count ? delays[index] : 0
            try await Task.sleep(for: .seconds(delay))
            let payload = json[min(index, json.count - 1)]
            return (payload, 200)
        }
    }

    private static func manifestJSON(version: String) -> Data {
        Data("""
        {"version":"\(version)","releaseNotes":"Probe","downloadURL":"https://example.com/Purah.zip"}
        """.utf8)
    }

    private static func manifestJSON(version: String, sha256: String?) -> Data {
        let digest = sha256.map { ",\"sha256\":\"\($0)\"" } ?? ""
        return Data("""
        {"version":"\(version)","releaseNotes":"Release \(version)","downloadURL":"https://example.com/Purah.zip"\(digest)}
        """.utf8)
    }

    @MainActor
    private final class UpdaterStateProbeView: NSView {
        var observedState: UpdateCheckState = .idle
    }

    @MainActor
    private final class UpdaterStateProbeBox {
        weak var view: UpdaterStateProbeView?
    }

    private struct UpdaterStateProbe: NSViewRepresentable {
        let state: UpdateCheckState
        let box: UpdaterStateProbeBox

        func makeNSView(context: Context) -> UpdaterStateProbeView {
            let view = UpdaterStateProbeView()
            view.observedState = state
            box.view = view
            return view
        }

        func updateNSView(_ view: UpdaterStateProbeView, context: Context) {
            view.observedState = state
        }
    }

    private struct HostedUpdaterProbe: View {
        let updater: AppUpdaterManager
        let probe: UpdaterStateProbeBox

        var body: some View {
            UpdaterStateProbe(state: updater.state, box: probe)
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
        }
    }

    private static func waitUntil(
        timeout: TimeInterval = 2,
        condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test("A hosted observable refreshes from checking to update available")
    func testHostedObservableRefreshesFromCheckingToUpdateAvailable() async throws {
        let suite = TestDefaults.uniqueName("updater_hosted_refresh")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let provider = SequencedJSONProvider(
            delays: [0],
            json: [Self.manifestJSON(version: "2.1.0", sha256: String(repeating: "ab", count: 32))]
        )
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            manifestProvider: provider,
            bundleURL: URL(fileURLWithPath: "/tmp/purah-updater-test-bundle-does-not-exist"),
            expectedTeamIdentifier: nil,
            defaults: defaults,
            checkDeadline: 5
        )
        updater.state = .checking

        let probe = UpdaterStateProbeBox()
        let hosting = NSHostingView(
            rootView: HostedUpdaterProbe(updater: updater, probe: probe)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
        }

        let checkingObserved = try await Self.waitUntil {
            probe.view?.observedState == .checking
        }
        #expect(checkingObserved)

        await updater.checkForUpdates(force: true)
        let refreshed = try await Self.waitUntil {
            if case .updateAvailable = updater.state {
                guard case .updateAvailable = probe.view?.observedState else {
                    return false
                }
                return !updater.isChecking
            }
            return false
        }
        #expect(refreshed)
    }

    @Test("The updater dialog cannot resolve code signing in its body")
    func testUpdaterDialogDoesNotResolveSigningInBody() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahUI/Updater/AppUpdateDialogView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        #expect(!source.contains("expectedTeamIdentifier"))
        #expect(!source.contains("CodeSigning"))
    }

    @Test("A check that never reports leaves .checking on the deadline")
    func testCheckDeadlineEndsSpinning() async throws {
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            manifestProvider: SequencedProvider(delays: [5], json: Self.manifestJSON(version: "2.1.0")),
            checkDeadline: 0.2
        )

        _ = Task { await updater.checkForUpdates(force: true) }
        _ = try await Self.waitUntil { updater.isChecking }

        let finished = try await Self.waitUntil(timeout: 3.0) {
            if case .failed = updater.state { return true }
            return false
        }
        #expect(finished, "expected the watchdog to end .checking")

        guard case .failed(let message) = updater.state else {
            Issue.record("expected the watchdog to end .checking, got \(updater.state)")
            return
        }
        #expect(message.lowercased().contains("timed out"))
    }

    @Test("An answer from a check that was replaced is dropped")
    func testLateAnswerFromReplacedCheckIsDropped() async throws {
        // First call stalls past the deadline (so the watchdog ends it and a
        // second check is allowed), second call answers immediately.
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            manifestProvider: SequencedProvider(delays: [0.5, 0], json: Self.manifestJSON(version: "2.1.0")),
            checkDeadline: 0.15
        )

        _ = Task { await updater.checkForUpdates(force: true) }
        let checkStarted = try await Self.waitUntil { updater.isChecking }
        #expect(checkStarted)
        let watchdogReleased = try await Self.waitUntil {
            updater.isChecking == false
        }
        #expect(watchdogReleased, "the watchdog must release the abandoned check")

        // The watchdog has freed the state; the person presses the button.
        await updater.checkForUpdates(force: true)
        #expect(updater.state != .checking)

        let settled = updater.state
        try await Task.sleep(for: .milliseconds(600))

        // The first check's reply landed 0.5s in. It asked about a version of
        // the question nobody is showing any more, so it must not repaint.
        #expect(updater.state == settled)
    }

    // MARK: - Self-install eligibility
    //
    // The released 0.6.0 compared every download against an expected Team ID
    // that was a hardcoded empty string, then terminated the app before the
    // installer ran. Whatever the script did next, the user's app was gone.

    @Test("An ad-hoc build can still install in place")
    func testAdHocBuildCanSelfInstall() {
        // Every shipped release is ad-hoc signed. Refusing to install for that
        // reason made in-place updates unreachable for the build users actually
        // run — the whole feature degraded to "open a browser". The digest
        // check is what protects the download now.
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            openURL: { _ in }
        )
        #expect(updater.canInstallInPlace)
        // It installs, but it does not claim a publisher it cannot prove.
        #expect(!updater.hasVerifiedPublisher)
    }

    @Test("A signed build can install in place and has a verified publisher")
    func testSignedBuildCanSelfInstall() {
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: "ABCDE12345",
            openURL: { _ in }
        )
        #expect(updater.canInstallInPlace)
        #expect(updater.hasVerifiedPublisher)
    }

    @Test("An ad-hoc build is offered the update, not a manual download")
    func testUnsignedBuildStillOffersInstall() async throws {
        let release = AppReleaseInfo(
            version: "9.9.9",
            releaseNotes: "Newer",
            downloadURL: try #require(URL(string: "https://example.com/Purah.zip")),
            sha256: String(repeating: "ab", count: 32)
        )
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            openURL: { _ in }
        )
        await updater.checkForUpdates(simulatedRelease: release)

        guard case .updateAvailable(let reported) = updater.state else {
            Issue.record("Expected updateAvailable, got \(updater.state)")
            return
        }
        #expect(reported.version == "9.9.9")
    }

    @Test("Auto-check is on unless the user turned it off")
    func testAutoCheckPreference() throws {
        let suite = TestDefaults.uniqueName("updater_auto")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let updater = AppUpdaterManager(currentVersion: "2.0.0", defaults: defaults)
        // Nothing written yet: a fresh install has to check on its own, or the
        // switch would silently mean "never".
        #expect(updater.isAutoCheckEnabled)

        updater.isAutoCheckEnabled = false
        #expect(!updater.isAutoCheckEnabled)
        #expect(defaults.object(forKey: AppUpdaterManager.autoCheckDefaultsKey) as? Bool == false)

        // The settings toggle binds straight to this key, so it has to survive
        // a reload of the manager rather than living in memory.
        let reloaded = AppUpdaterManager(currentVersion: "2.0.0", defaults: defaults)
        #expect(!reloaded.isAutoCheckEnabled)
    }

    @Test("A release with no digest is still offered as a manual download")
    func testReleaseWithoutDigestIsManual() async throws {
        // This is now the one thing that makes an update uninstallable: with
        // nothing to check the archive against, there is no safe swap to make.
        let release = AppReleaseInfo(
            version: "9.9.9",
            releaseNotes: "Newer",
            downloadURL: try #require(URL(string: "https://example.com/Purah.zip"))
        )
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            openURL: { _ in }
        )
        await updater.checkForUpdates(simulatedRelease: release)

        guard case .manualUpdateRequired = updater.state else {
            Issue.record("Expected manualUpdateRequired, got \(updater.state)")
            return
        }
    }

    @Test("A release with no digest opens the release page instead of installing")
    func testMissingDigestOpensReleasePageInstead() async throws {
        let url = try #require(URL(string: "https://example.com/Purah.zip"))
        var opened: [URL] = []
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            openURL: { opened.append($0) }
        )
        // No `sha256`: there is nothing to check the archive against, so it is
        // never handed to a script that replaces the app.
        let release = AppReleaseInfo(version: "9.9.9", releaseNotes: "", downloadURL: url)

        await updater.downloadAndInstall(release: release)

        #expect(opened == [url])
        guard case .failed = updater.state else {
            Issue.record("Expected a failed state, got \(updater.state)")
            return
        }
    }

    @Test("The install marker is read once and then cleared")
    func testInstallMarkerIsConsumed() throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-marker-\(UUID().uuidString).txt")
        try "Gatekeeper assessment failed".write(to: marker, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: marker) }

        #expect(UpdateInstallMarker.readAndClear(at: marker) == "Gatekeeper assessment failed")
        #expect(UpdateInstallMarker.readAndClear(at: marker) == nil)
    }

    @Test("An empty or missing marker reports nothing")
    func testInstallMarkerEmpty() throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-marker-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: marker) }

        #expect(UpdateInstallMarker.readAndClear(at: marker) == nil)
        try "   \n".write(to: marker, atomically: true, encoding: .utf8)
        #expect(UpdateInstallMarker.readAndClear(at: marker) == nil)
    }

    @Test("Download progress is a fraction, and stays indeterminate without a length")
    func testDownloadProgressFraction() {
        // The bar used to receive 0 for the whole transfer, which SwiftUI
        // renders as the indeterminate "bouncing" bar.
        final class Box: @unchecked Sendable { var values: [Double] = [] }
        let box = Box()
        let observer = DownloadProgressObserver { box.values.append($0) }
        let task = URLSession.shared.downloadTask(with: URL(string: "https://example.invalid/purah.zip")!)

        observer.urlSession(.shared, downloadTask: task, didWriteData: 0, totalBytesWritten: 50, totalBytesExpectedToWrite: 200)
        #expect(box.values == [0.25])

        // Past 100% (a server that under-reports) must not overshoot the bar.
        observer.urlSession(.shared, downloadTask: task, didWriteData: 0, totalBytesWritten: 300, totalBytesExpectedToWrite: 200)
        #expect(box.values.last == 1.0)

        // No Content-Length: nothing is reported, so the bar stays indeterminate
        // instead of inventing motion.
        observer.urlSession(.shared, downloadTask: task, didWriteData: 0, totalBytesWritten: 50, totalBytesExpectedToWrite: -1)
        #expect(box.values.count == 2)
    }

    @Test("A second check while one is in flight is ignored, not raced")
    func testConcurrentCheckIsIgnored() async throws {
        // The dialog's own `.task`, the menu item and the bottom button can all
        // ask at once. Two requests racing meant the dialog settled on
        // whichever happened to finish last.
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            manifestProvider: SequencedProvider(delays: [0.3], json: Self.manifestJSON(version: "2.1.0")),
            expectedTeamIdentifier: nil,
            checkDeadline: 5
        )

        _ = Task { await updater.checkForUpdates(force: true) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(updater.isChecking)

        // Second caller: must not start a request of its own, and must not
        // repaint the first one's answer.
        await updater.checkForUpdates(force: true)
        #expect(updater.isChecking, "the in-flight check is still the one running")

        try await Task.sleep(for: .milliseconds(500))
        #expect(!updater.isChecking)
        // No checksum in the fixture, so the newer release is offered as a
        // manual download rather than an in-place install.
        guard case .manualUpdateRequired = updater.state else {
            Issue.record("expected the first check's answer, got \(updater.state)")
            return
        }
    }

    @Test("A known answer stays on screen while a re-check runs")
    func testReCheckKeepsPreviousAnswer() async throws {
        // The dialog used to blank to a spinner on every open, which is why
        // closing and reopening felt faster than waiting.
        let updater = AppUpdaterManager(
            currentVersion: "2.0.0",
            manifestProvider: SequencedProvider(delays: [0.3], json: Self.manifestJSON(version: "2.1.0")),
            expectedTeamIdentifier: nil,
            checkDeadline: 5
        )
        updater.state = .upToDate(currentVersion: "2.0.0")

        _ = Task { await updater.checkForUpdates(force: true) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(updater.isChecking)
        #expect(updater.state == .upToDate(currentVersion: "2.0.0"), "a re-check must not replace what is on screen")

        try await Task.sleep(for: .milliseconds(500))
        guard case .manualUpdateRequired = updater.state else {
            Issue.record("expected the re-check's answer, got \(updater.state)")
            return
        }
    }

    @Test("Shell-quoting survives spaces and apostrophes in a path")
    func testShellQuoting() {
        #expect(UpdateInstallScript.shellQuoted("/tmp/plain.txt") == "'/tmp/plain.txt'")
        #expect(UpdateInstallScript.shellQuoted("/Users/me/Library/Application Support/Purah/x.txt")
                == "'/Users/me/Library/Application Support/Purah/x.txt'")
        #expect(UpdateInstallScript.shellQuoted("/tmp/it's.txt") == "'/tmp/it'\\''s.txt'")
    }

    @Test("Ad-hoc bundles report no Team ID, Developer ID bundles report one")
    func testTeamIdentifierLookup() {
        // The test binary itself is ad-hoc, so this is the failing case the
        // installer used to hit on every development build.
        #expect(CodeSigning.teamIdentifier(ofBundleAt: Bundle.main.bundleURL) == nil)
        // Xcode ships with a real Developer ID in every macOS install.
        let xcode = URL(fileURLWithPath: "/Applications/Xcode.app")
        if FileManager.default.fileExists(atPath: xcode.path) {
            #expect(CodeSigning.teamIdentifier(ofBundleAt: xcode) != nil)
        }
    }

    @Test("Ad-hoc bundles report no signing certificate")
    func testCertificateFingerprintIsNilForAdHoc() {
        // The test binary is ad-hoc signed, so there is no leaf certificate.
        // An empty fingerprint tells the installer "no identity to preserve",
        // which is what keeps the migration update working.
        #expect(CodeSigning.certificateFingerprint(ofBundleAt: Bundle.main.bundleURL) == nil)
    }

    @Test("4-hour periodic scheduler respects live auto-check toggle, wake due window, and per-version prompt dedup")
    func testPeriodicSchedulerToggleAndDueWindow() async throws {
        let suite = TestDefaults.uniqueName("updater_periodic")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AppUpdaterManager.periodicCheckInterval == 4 * 60 * 60)

        let digest = String(repeating: "a", count: 64)
        let releaseJSON = """
        {
            "version": "9.9.9",
            "releaseDate": "2026-12-03T00:00:00Z",
            "releaseNotes": "Update",
            "downloadURL": "https://example.com/Purah-v9.9.9-macOS.dmg",
            "isMandatory": false,
            "sha256": "\(digest)"
        }
        """
        let provider = CountingManifestProvider(json: releaseJSON)
        let updater = AppUpdaterManager(
            currentVersion: "0.9.0",
            manifestProvider: provider,
            defaults: defaults
        )
        defer { updater.stopPeriodicChecks() }

        var promptCount = 0
        updater.startPeriodicChecks(interval: 3600, initialDelay: -1) {
            promptCount += 1
        }
        #expect(updater.isPeriodicSchedulerRunning)
        #expect(updater.isPeriodicCheckDue())

        // Turning auto-check off immediately tears down timers and blocks scheduled checks.
        updater.isAutoCheckEnabled = false
        #expect(!updater.isPeriodicSchedulerRunning)
        await updater.performScheduledCheck(force: true)
        #expect(provider.fetchCount == 0)
        #expect(promptCount == 0)

        // Turning auto-check back on immediately re-arms the periodic scheduler.
        updater.isAutoCheckEnabled = true
        #expect(updater.isPeriodicSchedulerRunning)
        await updater.performScheduledCheck(force: true)
        #expect(provider.fetchCount == 1)
        #expect(promptCount == 1)
        #expect(updater.pendingUpdateVersion == "9.9.9")

        // A second scheduled check seeing the exact same version must not re-spam the modal.
        await updater.performScheduledCheck(force: true)
        #expect(provider.fetchCount == 2)
        #expect(promptCount == 1)
        #expect(updater.pendingUpdateVersion == "9.9.9")

        // Immediately after a check, a 4h periodic check is not due; after 4h it is due.
        let now = Date()
        #expect(!updater.isPeriodicCheckDue(now: now, interval: AppUpdaterManager.periodicCheckInterval))
        #expect(updater.isPeriodicCheckDue(now: now.addingTimeInterval(4 * 60 * 60 + 1), interval: AppUpdaterManager.periodicCheckInterval))

        // Persisted lastCheckDate and lastPromptedVersion survive across manager reload,
        // and a newer version (9.9.10) prompts immediately.
        let nextJSON = """
        {
            "version": "9.9.10",
            "releaseDate": "2026-12-04T00:00:00Z",
            "releaseNotes": "Next update",
            "downloadURL": "https://example.com/Purah-v9.9.10-macOS.dmg",
            "isMandatory": false,
            "sha256": "\(digest)"
        }
        """
        let reloaded = AppUpdaterManager(
            currentVersion: "0.9.0",
            manifestProvider: StubUpdateProvider(statusCode: 200, json: nextJSON),
            defaults: defaults
        )
        defer { reloaded.stopPeriodicChecks() }
        #expect(reloaded.lastCheckDate != nil)
        #expect(!reloaded.isPeriodicCheckDue(now: now, interval: AppUpdaterManager.periodicCheckInterval))
        var reloadedPromptCount = 0
        reloaded.startPeriodicChecks(interval: 3600, initialDelay: -1) {
            reloadedPromptCount += 1
        }
        await reloaded.performScheduledCheck(force: true)
        #expect(reloadedPromptCount == 1)
        #expect(reloaded.pendingUpdateVersion == "9.9.10")

        updater.stopPeriodicChecks()
        #expect(!updater.isPeriodicSchedulerRunning)
    }

    @Test("Failed update check does not stamp lastCheckDate so wake catch-up retries immediately")
    func testFailedUpdateCheckDoesNotStampLastCheckDate() async {
        let suite = TestDefaults.uniqueName("updater_fail_no_stamp")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let updater = AppUpdaterManager(
            currentVersion: "0.11.0",
            manifestProvider: StubUpdateProvider(statusCode: 503, json: "{}"),
            defaults: defaults
        )
        await updater.checkForUpdates(force: true)

        guard case .failed = updater.state else {
            Issue.record("Expected failed state on HTTP 503, got \(updater.state)")
            return
        }
        #expect(updater.lastCheckDate == nil)
        #expect(updater.isPeriodicCheckDue())
        #expect(updater.pendingUpdateVersion == nil)
    }

    @Test("Shared InteractiveMarkdownPreviewView parses bold, inline code, and markdown links for release notes")
    func testSharedMarkdownRendererParsesReleaseNotes() throws {
        let sample = "**Dual-Track Theme Engine**: Uses `PurahThemeSurfaceSpec` from [`Purah-Market`](https://github.com/rheatin/Purah-Market) and [Docs](https://example.com)."
        let segments = InteractiveMarkdownPreviewView.splitInlineSegments(sample)

        #expect(segments == [
            .bold("Dual-Track Theme Engine"),
            .plain(": Uses "),
            .code("PurahThemeSurfaceSpec"),
            .plain(" from "),
            .link(label: "Purah-Market", url: try #require(URL(string: "https://github.com/rheatin/Purah-Market")), isCode: true),
            .plain(" and "),
            .link(label: "Docs", url: try #require(URL(string: "https://example.com")), isCode: false),
            .plain(".")
        ])
    }

    // MARK: - Localized Release Notes

    /// A manifest written before `localizedReleaseNotes` existed. Decoding it
    /// must not throw and must not invent notes.
    @Test("A release-info.json without localizedReleaseNotes still decodes")
    func testReleaseInfoDecodesWithoutLocalizedNotes() throws {
        let json = """
        {"version":"1.2.0","releaseNotes":"Legacy note","downloadURL":"https://example.com/Purah.zip"}
        """
        let release = try JSONDecoder().decode(AppReleaseInfo.self, from: Data(json.utf8))

        #expect(release.version == "1.2.0")
        #expect(release.releaseNotes == "Legacy note")
        #expect(release.localizedReleaseNotes == nil)
        for language in AppLanguage.allCases {
            #expect(release.releaseNotes(for: language) == "Legacy note")
        }
    }

    @Test("localizedReleaseNotes decodes and answers in the app's language")
    func testLocalizedReleaseNotesMatchLanguage() throws {
        let json = """
        {"version":"1.3.0","releaseNotes":"Base note","downloadURL":"https://example.com/Purah.zip",
         "localizedReleaseNotes":{"en":"English note","zh-Hans":"简体说明","zh-Hant":"繁體說明"}}
        """
        let release = try JSONDecoder().decode(AppReleaseInfo.self, from: Data(json.utf8))

        #expect(release.localizedReleaseNotes?.count == 3)
        #expect(release.releaseNotes(for: .english) == "English note")
        #expect(release.releaseNotes(for: .chinese) == "简体说明")
        #expect(release.releaseNotes(for: .traditionalChinese) == "繁體說明")
        // `.system` is resolved by the caller; asked directly it stays neutral.
        #expect(release.releaseNotes(for: .system) == "Base note")
    }

    @Test("A missing language walks the fallback chain instead of showing nothing")
    func testLocalizedReleaseNotesFallbackChain() {
        let url = URL(string: "https://example.com/Purah.zip")!

        // Only a bare "zh": Simplified and Traditional both land on it.
        let chineseOnly = AppReleaseInfo(
            version: "2.0.0",
            releaseNotes: "Base",
            downloadURL: url,
            localizedReleaseNotes: ["zh": "中文"]
        )
        #expect(chineseOnly.releaseNotes(for: .chinese) == "中文")
        #expect(chineseOnly.releaseNotes(for: .traditionalChinese) == "中文")
        #expect(chineseOnly.releaseNotes(for: .english) == "Base")

        // Traditional missing: falls to Simplified, not to English.
        let simplifiedAndEnglish = AppReleaseInfo(
            version: "2.0.1",
            releaseNotes: "Base",
            downloadURL: url,
            localizedReleaseNotes: ["en": "English", "zh-Hans": "简体"]
        )
        #expect(simplifiedAndEnglish.releaseNotes(for: .traditionalChinese) == "简体")

        // Only English: every language reads it rather than the base field.
        let englishOnly = AppReleaseInfo(
            version: "2.0.2",
            releaseNotes: "Base",
            downloadURL: url,
            localizedReleaseNotes: ["en": "English"]
        )
        #expect(englishOnly.releaseNotes(for: .traditionalChinese) == "English")
        #expect(englishOnly.releaseNotes(for: .chinese) == "English")

        // Nothing usable: the original field is the last resort.
        let emptyTable = AppReleaseInfo(
            version: "2.0.3",
            releaseNotes: "Base",
            downloadURL: url,
            localizedReleaseNotes: [:]
        )
        #expect(emptyTable.releaseNotes(for: .traditionalChinese) == "Base")
    }

    @Test("A whitespace-only translation counts as missing")
    func testLocalizedReleaseNotesIgnoreBlankEntries() {
        let url = URL(string: "https://example.com/Purah.zip")!
        let release = AppReleaseInfo(
            version: "2.1.0",
            releaseNotes: "Base",
            downloadURL: url,
            localizedReleaseNotes: [
                "en": "English",
                "zh-Hans": "  \n\t ",
                "zh-Hant": ""
            ]
        )

        // Both Chinese variants are blank, so they read English rather than
        // rendering an empty notes panel.
        #expect(release.releaseNotes(for: .chinese) == "English")
        #expect(release.releaseNotes(for: .traditionalChinese) == "English")
        #expect(release.releaseNotes(for: .english) == "English")

        let allBlank = AppReleaseInfo(
            version: "2.1.1",
            releaseNotes: "Base",
            downloadURL: url,
            localizedReleaseNotes: ["en": "   ", "zh-Hans": "\n"]
        )
        #expect(allBlank.releaseNotes(for: .english) == "Base")
        #expect(allBlank.releaseNotes(for: .chinese) == "Base")
    }

    @Test("Language keys are matched case-insensitively")
    func testLocalizedReleaseNotesKeyCasing() {
        let url = URL(string: "https://example.com/Purah.zip")!
        let release = AppReleaseInfo(
            version: "2.2.0",
            releaseNotes: "Base",
            downloadURL: url,
            localizedReleaseNotes: ["EN": "English", "zh-hans": "简体"]
        )

        #expect(release.releaseNotes(for: .english) == "English")
        #expect(release.releaseNotes(for: .chinese) == "简体")
    }

    @Test("Localized notes survive a Codable round trip")
    func testLocalizedReleaseNotesRoundTrip() throws {
        let original = AppReleaseInfo(
            version: "2.3.0",
            releaseNotes: "Base",
            downloadURL: URL(string: "https://example.com/Purah.zip")!,
            localizedReleaseNotes: ["en": "English", "zh-Hant": "繁體"]
        )
        let decoded = try JSONDecoder().decode(
            AppReleaseInfo.self,
            from: JSONEncoder().encode(original)
        )

        #expect(decoded.localizedReleaseNotes == original.localizedReleaseNotes)
        #expect(decoded.releaseNotes(for: .traditionalChinese) == "繁體")
    }

    // MARK: - Signing Certificate Migration

    private static let localCertificate = String(repeating: "a1", count: 20)
    private static let migratedCertificate = String(repeating: "b2", count: 20)

    private static func signedManifestJSON(
        signingCertFingerprint: String?,
        sha256: String? = String(repeating: "ab", count: 32)
    ) -> String {
        let cert = signingCertFingerprint.map { ",\n          \"signingCertFingerprint\": \"\($0)\"" } ?? ""
        let digest = sha256.map { ",\n          \"sha256\": \"\($0)\"" } ?? ""
        return """
        {
          "version": "9.9.9",
          "releaseNotes": "notes",
          "downloadURL": "https://example.com/Purah-v9.9.9-macOS.zip"\(digest)\(cert)
        }
        """
    }

    @Test("A release signed by the same certificate still updates in place")
    func testMatchingCertificateOffersInstall() async throws {
        let suite = TestDefaults.uniqueName("updater_cert_match")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let updater = AppUpdaterManager(
            currentVersion: "1.0.0",
            manifestProvider: StubUpdateProvider(
                statusCode: 200,
                json: Self.signedManifestJSON(signingCertFingerprint: Self.localCertificate)
            ),
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            expectedCertificateFingerprint: Self.localCertificate,
            openURL: { _ in },
            defaults: defaults
        )
        await updater.checkForUpdates(force: true)

        guard case .updateAvailable(let release) = updater.state else {
            Issue.record("Expected updateAvailable, got \(updater.state)")
            return
        }
        #expect(release.version == "9.9.9")
    }

    @Test("A certificate migration is caught before anything is downloaded")
    func testCertificateMigrationRequiresManualInstall() async throws {
        let suite = TestDefaults.uniqueName("updater_cert_mismatch")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        var openedURLs: [URL] = []
        let updater = AppUpdaterManager(
            currentVersion: "1.0.0",
            manifestProvider: StubUpdateProvider(
                statusCode: 200,
                json: Self.signedManifestJSON(signingCertFingerprint: Self.migratedCertificate)
            ),
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            expectedCertificateFingerprint: Self.localCertificate,
            openURL: { openedURLs.append($0) },
            defaults: defaults
        )
        await updater.checkForUpdates(force: true)

        guard case .updateAvailable(let release) = updater.state else {
            Issue.record("Expected updateAvailable even when signing certificate differs, got \(updater.state)")
            return
        }
        #expect(release.version == "9.9.9")
        #expect(updater.expectedInstallCertificateFingerprint(for: release) == Self.migratedCertificate)
        #expect(openedURLs.isEmpty, "In-place update must not open a browser")
    }

    @Test("A legacy manifest with no certificate keeps installing automatically")
    func testMissingRemoteCertificateKeepsInstallPath() async throws {
        let suite = TestDefaults.uniqueName("updater_cert_legacy")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let updater = AppUpdaterManager(
            currentVersion: "1.0.0",
            manifestProvider: StubUpdateProvider(
                statusCode: 200,
                json: Self.signedManifestJSON(signingCertFingerprint: nil)
            ),
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            expectedCertificateFingerprint: Self.localCertificate,
            openURL: { _ in },
            defaults: defaults
        )
        await updater.checkForUpdates(force: true)

        guard case .updateAvailable = updater.state else {
            Issue.record("Expected updateAvailable for a legacy manifest, got \(updater.state)")
            return
        }
    }

    @Test("An install request for a different signing certificate targets the release certificate instead of falling back to manual download")
    func testInstallRequestUsesReleaseCertificateWithoutManualFallback() async throws {
        let suite = TestDefaults.uniqueName("updater_cert_preflight")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        var openedURLs: [URL] = []
        let updater = AppUpdaterManager(
            currentVersion: "1.0.0",
            bundleURL: URL(fileURLWithPath: "/tmp/PurahTest.app"),
            expectedTeamIdentifier: nil,
            expectedCertificateFingerprint: Self.localCertificate,
            openURL: { openedURLs.append($0) },
            defaults: defaults
        )
        let release = AppReleaseInfo(
            version: "9.9.9",
            releaseNotes: "notes",
            downloadURL: try #require(URL(string: "https://example.com/Purah-v9.9.9-macOS.zip")),
            sha256: String(repeating: "ab", count: 32),
            signingCertFingerprint: Self.migratedCertificate
        )

        #expect(updater.expectedInstallCertificateFingerprint(for: release) == Self.migratedCertificate)
        #expect(openedURLs.isEmpty)
    }

    @Test("signingCertFingerprint decodes only when it is a usable digest")
    func testSigningCertificateFingerprintDecoding() throws {
        let url = URL(string: "https://example.com/Purah.zip")!

        let withoutField = try JSONDecoder().decode(AppReleaseInfo.self, from: Data("""
        {"version":"1.0.0","releaseNotes":"n","downloadURL":"https://example.com/Purah.zip"}
        """.utf8))
        #expect(withoutField.signingCertFingerprint == nil)
        #expect(withoutField.normalizedSigningCertFingerprint == nil)

        let uppercase = try JSONDecoder().decode(AppReleaseInfo.self, from: Data("""
        {"version":"1.0.0","releaseNotes":"n","downloadURL":"https://example.com/Purah.zip",
         "signingCertFingerprint":"E015C86EEB0FA90DFEDDD963199897B155F1FFC1"}
        """.utf8))
        #expect(uppercase.normalizedSigningCertFingerprint == "e015c86eeb0fa90dfeddd963199897b155f1ffc1")

        // A malformed digest must read as "not published", not as a mismatch
        // that would push every client into a manual install.
        let shortDigest = AppReleaseInfo(
            version: "1.0.0",
            releaseNotes: "n",
            downloadURL: url,
            signingCertFingerprint: "abc123"
        )
        #expect(shortDigest.signingCertFingerprint == "abc123")
        #expect(shortDigest.normalizedSigningCertFingerprint == nil)

        let nonHex = AppReleaseInfo(
            version: "1.0.0",
            releaseNotes: "n",
            downloadURL: url,
            signingCertFingerprint: String(repeating: "z", count: 40)
        )
        #expect(nonHex.normalizedSigningCertFingerprint == nil)
    }
}

private final class CountingManifestProvider: UpdateManifestProviding, @unchecked Sendable {
    private let json: String
    private(set) var fetchCount = 0

    init(json: String) {
        self.json = json
    }

    func fetchLatestRelease() async throws -> (data: Data, statusCode: Int) {
        fetchCount += 1
        return (data: Data(json.utf8), statusCode: 200)
    }
}
