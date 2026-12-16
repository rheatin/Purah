// Tests/PurahCoreTests/SigningIdentityTests.swift
import Testing
import Foundation
@testable import PurahCore

/// macOS binds every TCC grant (Calendar, Reminders, Microphone) to the app's
/// designated requirement. For an ad-hoc build that is the cdhash, which
/// changes on every rebuild, so every update re-prompts. A stable certificate
/// fixes it — but only if every artifact uses the same one.
///
/// These tests pin the two halves of that promise: `SigningIdentity.lock` names
/// exactly one certificate, and both build scripts refuse to sign with anything
/// else. A release signed by a different certificate silently resets every
/// user's permissions, which is invisible until someone notices Calendar is
/// asking again.
@Suite("Pinned Signing Identity")
struct SigningIdentityTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PurahCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func runBash(_ script: String, environment: [String: String] = [:]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        process.currentDirectoryURL = Self.repoRoot
        var env = ProcessInfo.processInfo.environment
        for (key, value) in environment { env[key] = value }
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    @Test("The lock file names exactly one SHA-1 certificate fingerprint")
    func testLockFileIsWellFormed() throws {
        let lock = Self.repoRoot.appendingPathComponent("SigningIdentity.lock")
        let text = try String(contentsOf: lock, encoding: .utf8)
        let fingerprints = text
            .components(separatedBy: .newlines)
            .filter { $0.hasPrefix("PURAH_SIGNING_FINGERPRINT=") }
        #expect(fingerprints.count == 1, "exactly one pinned identity, not \(fingerprints.count)")

        let value = fingerprints[0]
            .replacingOccurrences(of: "PURAH_SIGNING_FINGERPRINT=", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            .lowercased()
        #expect(value.count == 40, "a SHA-1 fingerprint is 40 hex characters, got \(value.count)")
        #expect(value.allSatisfy { $0.isHexDigit })
    }

    @Test("The resolver reads the pinned fingerprint from the lock file")
    func testPinnedFingerprintResolves() throws {
        let lock = Self.repoRoot.appendingPathComponent("SigningIdentity.lock")
        let text = try String(contentsOf: lock, encoding: .utf8)
        let expected = try #require(
            text.components(separatedBy: .newlines)
                .first { $0.hasPrefix("PURAH_SIGNING_FINGERPRINT=") }?
                .replacingOccurrences(of: "PURAH_SIGNING_FINGERPRINT=", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                .lowercased()
        )

        let result = runBash("source ./signing-identity.sh && purah_pinned_signing_fingerprint .")
        #expect(result.status == 0)
        #expect(result.output.trimmingCharacters(in: .whitespacesAndNewlines) == expected)
    }

    @Test("An ad-hoc identity is refused while a certificate is pinned")
    func testAdHocIdentityIsRefused() {
        let result = runBash("source ./signing-identity.sh && purah_require_pinned_identity . -")
        #expect(result.status != 0, "ad-hoc must be refused: it resets TCC grants on update")
        #expect(result.output.contains("Calendar/Reminders"))
    }

    @Test("A deliberate migration can opt out with PURAH_ALLOW_IDENTITY_CHANGE=1")
    func testEscapeHatchAllowsMigration() {
        let result = runBash(
            "source ./signing-identity.sh && purah_require_pinned_identity . -",
            environment: ["PURAH_ALLOW_IDENTITY_CHANGE": "1"]
        )
        #expect(result.status == 0, "the one migration release must be able to change identity")
    }

    @Test("The pinned certificate itself passes the gate when provisioned")
    func testPinnedIdentityPassesWhenProvisioned() {
        let listing = runBash("security find-identity -v -p codesigning 2>/dev/null")
        guard listing.output.contains("\"Purah Local\"") else {
            // A CI runner has no local certificate; the refusal cases above are
            // the ones that must hold everywhere.
            return
        }
        let result = runBash("source ./signing-identity.sh && purah_require_pinned_identity . 'Purah Local'")
        #expect(result.status == 0, "\(result.output)")
    }

    @Test("Both build entry points enforce the pinned identity")
    func testBuildAndReleaseEnforcePinnedIdentity() throws {
        for script in ["build.sh", "release.sh"] {
            let text = try String(
                contentsOf: Self.repoRoot.appendingPathComponent(script),
                encoding: .utf8
            )
            #expect(
                text.contains("purah_require_pinned_identity"),
                "\(script) must refuse a signing identity that is not the pinned one"
            )
        }
    }

    @Test("Both build and release scripts sign PurahPluginHost with its entitlements and identifier")
    func testBuildAndReleaseSignPluginHost() throws {
        for script in ["build.sh", "release.sh"] {
            let text = try String(
                contentsOf: Self.repoRoot.appendingPathComponent(script),
                encoding: .utf8
            )
            #expect(
                text.contains("PurahPluginHost"),
                "\(script) must sign the embedded PurahPluginHost helper"
            )
            #expect(
                text.contains("PurahPluginHost.entitlements"),
                "\(script) must apply PurahPluginHost.entitlements when signing PurahPluginHost"
            )
            #expect(
                text.contains("com.rheatin.purah.plugin-host"),
                "\(script) must sign PurahPluginHost with identifier com.rheatin.purah.plugin-host"
            )
        }
    }

    @Test("The installer verifies certificate continuity before swapping bundles")
    func testInstallerChecksCertificateContinuity() throws {
        let script = UpdateInstallScript.source(markerPath: "/tmp/purah-test-marker")
        #expect(script.contains("EXPECTED_CERT_FINGERPRINT=\"$5\""))
        #expect(script.contains("SCRIPT_SELF=\"$0\""), "the script path is $0, not a sixth argument")
        #expect(script.contains("--extract-certificates"))
        #expect(script.contains("different certificate"))
        // The continuity check must run before the swap, or it would reject an
        // update after it had already replaced the app.
        let continuity = try #require(script.range(of: "EXPECTED_CERT_FINGERPRINT\" ]]; then"))
        let swap = try #require(script.range(of: "# 7. Swap."))
        #expect(continuity.lowerBound < swap.lowerBound)
    }
}
