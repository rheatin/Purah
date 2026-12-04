// Tests/PurahCoreTests/SigningIdentityChangeNoticeTests.swift
import Testing
import Foundation
@testable import PurahCore

/// The notice exists to explain one specific re-prompt: the launch where an
/// ad-hoc build is replaced by a certificate-signed one. TCC cannot carry the
/// grant across that boundary, so the app can only make the prompt legible.
/// These tests pin the decision table and the persisted previous identity.
@Suite("Signing Identity Change Notice")
struct SigningIdentityChangeNoticeTests {

    private func makeDefaults() -> UserDefaults {
        let suiteName = "SigningIdentityChangeNoticeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test("A fresh install stays silent")
    func testFreshInstallIsSilent() {
        #expect(
            SigningIdentityChangeNotice.evaluate(
                currentFingerprint: "abc123",
                previousFingerprint: nil,
                hasRunBefore: false
            ) == .none
        )
    }

    @Test("Ad-hoc to certificate reports the migration")
    func testMigrationFromAdHoc() {
        #expect(
            SigningIdentityChangeNotice.evaluate(
                currentFingerprint: "certificate",
                previousFingerprint: nil,
                hasRunBefore: true
            ) == .migratedFromAdHoc
        )
    }

    @Test("A changed certificate reports an identity change")
    func testChangedCertificate() {
        #expect(
            SigningIdentityChangeNotice.evaluate(
                currentFingerprint: "new-certificate",
                previousFingerprint: "old-certificate",
                hasRunBefore: true
            ) == .identityChanged
        )
    }

    @Test("The same certificate stays silent")
    func testSameCertificateIsSilent() {
        #expect(
            SigningIdentityChangeNotice.evaluate(
                currentFingerprint: "certificate",
                previousFingerprint: "certificate",
                hasRunBefore: true
            ) == .none
        )
    }

    @Test("Certificate to ad-hoc reports an identity change")
    func testCertificateToAdHoc() {
        #expect(
            SigningIdentityChangeNotice.evaluate(
                currentFingerprint: nil,
                previousFingerprint: "certificate",
                hasRunBefore: true
            ) == .identityChanged
        )
    }

    @Test("noteLaunch persists the current fingerprint and reports once")
    func testNoteLaunchPersistsFingerprint() {
        let defaults = makeDefaults()

        let first = SigningIdentityChangeNotice.noteLaunch(
            currentFingerprint: "certificate-a",
            hasRunBefore: true,
            defaults: defaults
        )
        #expect(first == .migratedFromAdHoc)
        #expect(
            defaults.string(forKey: SigningIdentityChangeNotice.lastFingerprintKey) == "certificate-a"
        )

        let second = SigningIdentityChangeNotice.noteLaunch(
            currentFingerprint: "certificate-a",
            hasRunBefore: true,
            defaults: defaults
        )
        #expect(second == .none)

        let third = SigningIdentityChangeNotice.noteLaunch(
            currentFingerprint: "certificate-b",
            hasRunBefore: true,
            defaults: defaults
        )
        #expect(third == .identityChanged)
        #expect(
            defaults.string(forKey: SigningIdentityChangeNotice.lastFingerprintKey) == "certificate-b"
        )
    }

    @Test("noteLaunch clears the fingerprint when the build is ad-hoc")
    func testNoteLaunchClearsFingerprintForAdHoc() {
        let defaults = makeDefaults()
        defaults.set("certificate-a", forKey: SigningIdentityChangeNotice.lastFingerprintKey)

        let outcome = SigningIdentityChangeNotice.noteLaunch(
            currentFingerprint: nil,
            hasRunBefore: true,
            defaults: defaults
        )
        #expect(outcome == .identityChanged)
        #expect(defaults.string(forKey: SigningIdentityChangeNotice.lastFingerprintKey) == nil)
    }
}
