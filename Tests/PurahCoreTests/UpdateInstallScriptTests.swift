// Tests/PurahCoreTests/UpdateInstallScriptTests.swift
import Testing
import Foundation
@testable import PurahCore

/// The install script is several hundred lines of bash inside a Swift string.
/// Nothing type-checks it. The version that shipped in 0.6.0 terminated the app
/// and then failed every time, so these tests run the generated script for
/// real:
///
/// - `bash -n` over the source catches syntax errors (an apostrophe inside a
///   `${VAR:-default}` expansion made the whole script unparseable).
/// - Each failure branch runs against a real zip and a real bundle, and must
///   leave the original app untouched, record a reason, and discard the
///   download.
/// - The rejection branches never touch `target`.
///
/// The success branch needs a Developer ID-signed, notarized replacement, which
/// no test machine has; it is covered by the failure paths around it.
@Suite("Update Install Script", .serialized)
struct UpdateInstallScriptTests {

    /// Scratch directory per test, cleaned up on exit.
    private func makeWorkspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @discardableResult
    private func run(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // A successful swap ends by relaunching the app. Point that at `true`
        // so running the suite never launches a fixture bundle.
        var environment = ProcessInfo.processInfo.environment
        environment["OPEN_CMD_OVERRIDE"] = "/usr/bin/true"
        process.environment = environment
        try? process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Writes the script, runs `bash -n`, returns the URL.
    @discardableResult
    private func writeScript(marker: String, workRoot: String, into directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("purah_relaunch.sh")
        let source = UpdateInstallScript.source(markerPath: marker, workRoot: workRoot)
        try source.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// A bundle directory that looks enough like an app for `codesign` to have
    /// an opinion about it.
    private func makeFakeBundle(named name: String, in directory: URL, payload: String) throws -> URL {
        let app = directory.appendingPathComponent(name, isDirectory: true)
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try payload.write(
            to: app.appendingPathComponent("Contents/Info.plist"),
            atomically: true, encoding: .utf8
        )
        try payload.write(
            to: macos.appendingPathComponent("Purah"),
            atomically: true, encoding: .utf8
        )
        return app
    }

    // MARK: - Syntax

    @Test("The generated script is valid bash")
    func testScriptParses() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let script = try writeScript(
            marker: root.appendingPathComponent("marker").path,
            workRoot: root.path,
            into: root
        )
        let status = run(["-n", script.path])
        #expect(status == 0, "bash rejected the generated install script")
    }

    @Test("APOSTROPHES and spaces in the marker path do not break parsing")
    func testScriptParsesWithAwkwardPaths() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let nasty = root.appendingPathComponent("it's a marker").path
        let script = try writeScript(marker: nasty, workRoot: root.path, into: root)
        #expect(run(["-n", script.path]) == 0)
    }

    // MARK: - Failure branches
    //
    // The app has already quit by the time this script runs. Every branch below
    // must therefore (a) leave the target bundle exactly as it was, (b) write a
    // reason the next launch can show, and (c) not leave the archive behind.

    private struct FailureScenario {
        let archive: URL
        let expectedReasonFragment: String
    }

    private func assertFailure(
        _ scenario: FailureScenario,
        teamID: String,
        certificateFingerprint: String = "",
        in root: URL,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let target = try makeFakeBundle(named: "Purah.app", in: root, payload: "original")
        let marker = root.appendingPathComponent("marker.txt")
        let script = try writeScript(marker: marker.path, workRoot: root.path, into: root)

        let status = run([
            script.path,
            "999999",                       // pid that is certainly not running
            scenario.archive.path,
            target.path,
            teamID,
            certificateFingerprint,
        ])

        #expect(status != 0, "the script must not report success", sourceLocation: sourceLocation)

        // Target untouched: still the original payload, no backup left behind.
        let original = try String(
            contentsOf: target.appendingPathComponent("Contents/MacOS/Purah"),
            encoding: .utf8
        )
        #expect(original == "original", "the original app must survive a failed update",
                sourceLocation: sourceLocation)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.contains(".backup.") }
        #expect(leftovers.isEmpty, "a failed swap must not leave a backup: \(leftovers)",
                sourceLocation: sourceLocation)

        // A reason was recorded for the next launch.
        let reason = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
        #expect(reason.contains(scenario.expectedReasonFragment),
                "expected the marker to mention \(scenario.expectedReasonFragment), got: \(reason)",
                sourceLocation: sourceLocation)

        // The download is gone, so a retry starts clean.
        #expect(!FileManager.default.fileExists(atPath: scenario.archive.path),
                "a rejected archive must be discarded", sourceLocation: sourceLocation)
    }

    private func makeZip(named name: String, containing bundle: URL, in root: URL) throws -> URL {
        let staging = root.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: bundle, to: staging.appendingPathComponent(bundle.lastPathComponent))
        let archive = root.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent",
                             staging.appendingPathComponent(bundle.lastPathComponent).path,
                             archive.path]
        try process.run()
        process.waitUntilExit()
        return archive
    }

    @Test("An archive without Purah.app fails and reports it")
    func testMissingBundleInArchive() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let staging = root.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try "readme".write(to: staging.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        let archive = root.appendingPathComponent("wrong.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", staging.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()

        try assertFailure(
            FailureScenario(archive: archive, expectedReasonFragment: "does not contain Purah.app"),
            teamID: "TEAM123456", in: root
        )
    }

    @Test("A corrupt archive fails and reports it")
    func testUnreadableArchive() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = root.appendingPathComponent("corrupt.zip")
        try "not a zip".write(to: archive, atomically: true, encoding: .utf8)

        try assertFailure(
            FailureScenario(archive: archive, expectedReasonFragment: "Could not extract"),
            teamID: "TEAM123456", in: root
        )
    }

    @Test("An unsigned replacement is rejected without touching the app")
    func testUnsignedReplacementRejected() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let payload = try makeFakeBundle(named: "Replacement.app", in: root, payload: "replacement")
        try FileManager.default.moveItem(
            at: payload,
            to: payload.deletingLastPathComponent().appendingPathComponent("Purah.app")
        )
        let bundle = root.appendingPathComponent("Purah.app")
        let archive = try makeZip(named: "replacement.zip", containing: bundle, in: root)

        try assertFailure(
            FailureScenario(archive: archive, expectedReasonFragment: "could not be verified"),
            teamID: "TEAM123456", in: root
        )
    }

    @Test("An ad-hoc signed replacement reports the wrong team")
    func testAdHocReplacementReportsTeamMismatch() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let (bundle, signedAdHoc) = try makeAdHocSignedBundle(in: root)
        let archive = try makeZip(named: "adhoc.zip", containing: bundle, in: root)

        // If ad-hoc signing is unavailable the integrity branch fires instead;
        // either way the target must survive, which is what this asserts.
        try assertFailure(
            FailureScenario(
                archive: archive,
                expectedReasonFragment: signedAdHoc ? "was signed by" : "could not be verified"
            ),
            teamID: "TEAM123456", in: root
        )
    }

    @Test("An ad-hoc build installs an ad-hoc signed replacement")
    func testAdHocBuildInstallsAdHocReplacement() throws {
        // The shipped build has no Team ID. Refusing here made in-place updates
        // unreachable for every real user; the archive's SHA-256 now gates the
        // download before this script runs, and step 4 still proves the bundle
        // matches its own signature.
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let (bundle, signedAdHoc) = try makeAdHocSignedBundle(in: root)
        guard signedAdHoc else {
            // Without working ad-hoc signing on this machine the integrity
            // branch correctly rejects it; that path is covered elsewhere.
            return
        }
        let archive = try makeZip(named: "adhoc.zip", containing: bundle, in: root)

        let target = try makeFakeBundle(named: "Purah.app", in: root, payload: "original")
        let marker = root.appendingPathComponent("marker.txt")
        let script = try writeScript(marker: marker.path, workRoot: root.path, into: root)

        let status = run([
            script.path, "999999", archive.path, target.path, "", "",
        ])

        #expect(status == 0, "an ad-hoc build must be able to replace itself")
        let installed = try String(
            contentsOf: target.appendingPathComponent("Contents/MacOS/Purah"),
            encoding: .utf8
        )
        #expect(installed == "replacement")
        // No reason recorded: nothing went wrong.
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        // The download is consumed, and no backup is left behind.
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.contains(".backup.") }
        #expect(leftovers.isEmpty)
    }

    @Test("A signed build still refuses a replacement with the wrong team")
    func testSignedBuildRejectsWrongTeam() throws {
        // Passing a real expected team must keep the strict check: this is the
        // branch a Developer ID build relies on.
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let (bundle, signedAdHoc) = try makeAdHocSignedBundle(in: root)
        let archive = try makeZip(named: "anon.zip", containing: bundle, in: root)

        try assertFailure(
            FailureScenario(
                archive: archive,
                expectedReasonFragment: signedAdHoc
                    ? "was signed by"
                    : "could not be verified"
            ),
            teamID: "TEAM123456", in: root
        )
    }

    // MARK: - Certificate continuity
    //
    // macOS keys Calendar/Reminders grants to the leaf certificate. The script
    // must refuse a swap that would change it, and must keep working for
    // ad-hoc builds, which have no certificate to preserve.

    @Test("A certificate-signed build refuses a replacement signed by another certificate")
    func testCertificateMismatchRejected() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        // A skipped fixture would make this test assert nothing, so build it
        // for real. `codesign --verify` checks integrity, not trust, so the
        // certificate does not need to be added to the trust settings.
        let bundle = try #require(try makeSelfSignedBundle(in: root),
                                  "could not create a certificate-signed fixture")
        let archive = try makeZip(named: "signed.zip", containing: bundle, in: root)

        // The running build's certificate is a different one, so installing
        // would re-prompt Calendar/Reminders and must be refused.
        try assertFailure(
            FailureScenario(
                archive: archive,
                expectedReasonFragment: "different certificate"
            ),
            teamID: "",
            certificateFingerprint: "db64b7e20ff13c3b0a4ca3b3ddce3826707155c9",
            in: root
        )
    }

    @Test("An ad-hoc replacement fails certificate continuity when one is expected")
    func testAdHocReplacementFailsCertificateContinuity() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let (bundle, signedAdHoc) = try makeAdHocSignedBundle(in: root)
        guard signedAdHoc else { return }
        let archive = try makeZip(named: "adhoc.zip", containing: bundle, in: root)

        try assertFailure(
            FailureScenario(
                archive: archive,
                expectedReasonFragment: "different certificate"
            ),
            teamID: "",
            certificateFingerprint: "db64b7e20ff13c3b0a4ca3b3ddce3826707155c9",
            in: root
        )
    }

    @Test("An empty expected fingerprint skips certificate continuity")
    func testEmptyFingerprintSkipsCertificateContinuity() throws {
        // The migration path: the running build is ad-hoc, so there is no
        // identity to preserve and the swap must still succeed.
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let (bundle, signedAdHoc) = try makeAdHocSignedBundle(in: root)
        guard signedAdHoc else { return }
        let archive = try makeZip(named: "adhoc.zip", containing: bundle, in: root)

        let target = try makeFakeBundle(named: "Purah.app", in: root, payload: "original")
        let marker = root.appendingPathComponent("marker.txt")
        let script = try writeScript(marker: marker.path, workRoot: root.path, into: root)

        let status = run([
            script.path, "999999", archive.path, target.path, "", "",
        ])

        #expect(status == 0)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test("A replacement signed by the expected certificate is accepted")
    func testMatchingCertificateAccepted() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let bundle = try #require(try makeSelfSignedBundle(in: root),
                                  "could not create a certificate-signed fixture")
        let fingerprint = try #require(CodeSigning.certificateFingerprint(ofBundleAt: bundle))
        let archive = try makeZip(named: "signed.zip", containing: bundle, in: root)

        let target = try makeFakeBundle(named: "Purah.app", in: root, payload: "original")
        let marker = root.appendingPathComponent("marker.txt")
        let script = try writeScript(marker: marker.path, workRoot: root.path, into: root)

        let status = run([
            script.path, "999999", archive.path, target.path, "", fingerprint,
        ])

        #expect(status == 0, "the same certificate must be allowed to update itself")
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    /// Signs a fixture with a throwaway self-signed certificate in a private
    /// keychain. Returns nil when the machine has no usable `openssl`/`codesign`.
    ///
    /// The certificate is deliberately *not* added to the trust settings:
    /// `codesign --verify` checks the seal, not the trust chain, and
    /// `add-trusted-cert` needs an interactive keychain that CI does not have.
    private func makeSelfSignedBundle(in root: URL) throws -> URL? {
        let work = root.appendingPathComponent("self-signed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let keychain = work.appendingPathComponent("test.keychain-db").path
        let password = "purah-test"
        var log: [String] = []

        func captureTool(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
            } catch {
                log.append("\(path) \(arguments.first ?? "") could not launch: \(error)")
                return (-1, "")
            }
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            if process.terminationStatus != 0 {
                log.append(
                    "\(path) \(arguments.first ?? "") exited \(process.terminationStatus): \(output)"
                )
            }
            return (process.terminationStatus, output)
        }

        func runTool(_ path: String, _ arguments: [String]) -> Int32 {
            captureTool(path, arguments).status
        }

        let (listStatus, listOutput) = captureTool("/usr/bin/security", ["list-keychains", "-d", "user"])
        guard listStatus == 0 else {
            print("SELF_SIGNED_FIXTURE_FAILED: \(log.joined(separator: "\n"))")
            return nil
        }
        let originalKeychains = listOutput
            .split(separator: "\n")
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
            .filter { !$0.isEmpty }
        var didChangeSearchList = false
        defer {
            if didChangeSearchList {
                _ = runTool(
                    "/usr/bin/security",
                    ["list-keychains", "-d", "user", "-s"] + originalKeychains
                )
            }
        }

        guard runTool("/usr/bin/security", ["create-keychain", "-p", password, keychain]) == 0,
              runTool("/usr/bin/security", ["set-keychain-settings", "-lut", "21600", keychain]) == 0,
              runTool("/usr/bin/security", ["unlock-keychain", "-p", password, keychain]) == 0 else {
            print("SELF_SIGNED_FIXTURE_FAILED: \(log.joined(separator: "\n"))")
            return nil
        }

        let key = work.appendingPathComponent("key.pem").path
        let certificate = work.appendingPathComponent("cert.pem").path
        let bundlePath = work.appendingPathComponent("Purah.app").path
        // `-addext` is not available in every LibreSSL build that ships on
        // macOS runners. A config file is accepted by both LibreSSL and
        // OpenSSL and keeps the certificate usable for code signing.
        let config = work.appendingPathComponent("openssl.cnf")
        try """
        [ req ]
        distinguished_name = req_distinguished_name
        x509_extensions = codesign
        prompt = no

        [ req_distinguished_name ]
        CN = Purah Test Signer

        [ codesign ]
        keyUsage = critical, digitalSignature
        extendedKeyUsage = critical, codeSigning
        basicConstraints = critical, CA:FALSE
        """.write(to: config, atomically: true, encoding: .utf8)
        guard runTool("/usr/bin/openssl", [
            "req", "-x509", "-newkey", "rsa:2048", "-keyout", key, "-out", certificate,
            "-days", "2", "-nodes", "-config", config.path,
        ]) == 0 else {
            print("SELF_SIGNED_FIXTURE_FAILED: \(log.joined(separator: "\n"))")
            return nil
        }

        let p12 = work.appendingPathComponent("id.p12").path
        let exportAttempts: [[String]] = [
            [
                "pkcs12", "-export", "-inkey", key, "-in", certificate,
                "-out", p12, "-passout", "pass:\(password)",
                "-macalg", "sha1",
                "-keypbe", "PBE-SHA1-3DES",
                "-certpbe", "PBE-SHA1-3DES",
            ],
            [
                "pkcs12", "-export", "-inkey", key, "-in", certificate,
                "-out", p12, "-passout", "pass:\(password)", "-legacy",
            ],
            [
                "pkcs12", "-export", "-inkey", key, "-in", certificate,
                "-out", p12, "-passout", "pass:\(password)",
            ],
        ]
        var exported = false
        for arguments in exportAttempts {
            if runTool("/usr/bin/openssl", arguments) == 0 {
                exported = true
                break
            }
            try? FileManager.default.removeItem(atPath: p12)
        }
        guard exported else {
            print("SELF_SIGNED_FIXTURE_FAILED: \(log.joined(separator: "\n"))")
            return nil
        }

        guard runTool("/usr/bin/security", [
            "import", p12, "-k", keychain, "-P", password,
            "-T", "/usr/bin/codesign", "-A",
        ]) == 0 else {
            print("SELF_SIGNED_FIXTURE_FAILED: \(log.joined(separator: "\n"))")
            return nil
        }
        // A key imported without its partition list is visible to
        // `security find-identity` but `codesign` cannot use it without a
        // GUI prompt, which a CI runner can never answer.
        _ = runTool("/usr/bin/security", [
            "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:",
            "-s", "-k", password, keychain,
        ])
        // macOS 15's `codesign --keychain` still requires the keychain to be
        // on the user's search list. Add it only for the signing call and put
        // the original list back before returning, including every failure path.
        guard runTool(
            "/usr/bin/security",
            ["list-keychains", "-d", "user", "-s", keychain] + originalKeychains
        ) == 0 else {
            print("SELF_SIGNED_FIXTURE_FAILED: \(log.joined(separator: "\n"))")
            return nil
        }
        didChangeSearchList = true

        let bundle = try makeFakeBundle(named: "Purah.app", in: work, payload: "replacement")
        let info = bundle.appendingPathComponent("Contents/Info.plist")
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key><string>Purah</string>
            <key>CFBundleIdentifier</key><string>com.purah.test.selfsigned</string>
            <key>CFBundleName</key><string>Purah</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleShortVersionString</key><string>9.9.9</string>
            <key>CFBundleVersion</key><string>1</string>
        </dict>
        </plist>
        """.write(to: info, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: bundle.appendingPathComponent("Contents/MacOS/Purah").path
        )

        guard runTool("/usr/bin/codesign", [
            "--force", "--deep", "--sign", "Purah Test Signer",
            "--keychain", keychain, "--timestamp=none", bundlePath,
        ]) == 0 else {
            print("SELF_SIGNED_FIXTURE_FAILED: \(log.joined(separator: "\n"))")
            return nil
        }

        let fingerprint = CodeSigning.certificateFingerprint(ofBundleAt: bundle)
        if fingerprint == nil {
            print("SELF_SIGNED_FIXTURE_FAILED: certificate fingerprint was nil after signing")
        }
        return fingerprint != nil ? bundle : nil
    }

    /// A `Purah.app` fixture that `codesign --verify` accepts. Returns whether
    /// ad-hoc signing actually succeeded on this machine.
    private func makeAdHocSignedBundle(in root: URL) throws -> (bundle: URL, signedAdHoc: Bool) {
        let staging = root.appendingPathComponent("new-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let bundle = try makeFakeBundle(named: "Purah.app", in: staging, payload: "replacement")

        // A bundle without these Info.plist keys cannot be signed at all.
        let info = bundle.appendingPathComponent("Contents/Info.plist")
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key><string>Purah</string>
            <key>CFBundleIdentifier</key><string>com.purah.test.replacement</string>
            <key>CFBundleName</key><string>Purah</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleShortVersionString</key><string>9.9.9</string>
            <key>CFBundleVersion</key><string>1</string>
        </dict>
        </plist>
        """.write(to: info, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: bundle.appendingPathComponent("Contents/MacOS/Purah").path
        )

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--deep", "--sign", "-", bundle.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        return (bundle, sign.terminationStatus == 0)
    }

    // MARK: - Preconditions

    @Test("The script refuses an archive that is neither zip nor dmg")
    func testUnknownArchiveType() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = root.appendingPathComponent("update.tar.gz")
        try "x".write(to: archive, atomically: true, encoding: .utf8)

        try assertFailure(
            FailureScenario(archive: archive, expectedReasonFragment: "neither a .zip nor a .dmg"),
            teamID: "TEAM123456", in: root
        )
    }
}
