import Foundation
import CryptoKit
import Darwin
import IOKit
import os
import Security
@preconcurrency import XPC
import PurahSMC
import PurahSMCProtocol

private let helperLogger = Logger(
    subsystem: "com.rheatin.purah.smc-helper",
    category: "daemon"
)

private typealias XPCConnectionGetAuditTokenFn = @convention(c) (
    xpc_connection_t,
    UnsafeMutablePointer<audit_token_t>
) -> Void

private let xpcConnectionGetAuditTokenFn: XPCConnectionGetAuditTokenFn? = {
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    guard let symbol = dlsym(rtldDefault, "xpc_connection_get_audit_token") else {
        return nil
    }
    return unsafeBitCast(symbol, to: XPCConnectionGetAuditTokenFn.self)
}()

enum PeerCodeVerifier {
    private static let adHocSignatureFlag: UInt32 = 0x0002

    static let defaultConfig: SMCPeerVerificationConfig = {
        var selfCode: SecCode?
        var selfLeafSHA256: Data?
        var selfIsAdHoc = false
        if SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode {
            let signingInfo = extractSigningInfo(for: selfCode)
            selfLeafSHA256 = signingInfo.leafCertificateSHA256
            selfIsAdHoc = signingInfo.isAdHoc
        }
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        return SMCPeerVerifierPolicy.makeDefaultConfig(
            selfLeafCertificateSHA256: selfLeafSHA256,
            selfIsAdHocSigned: selfIsAdHoc,
            isDebugBuild: isDebugBuild
        )
    }()

    static func auditToken(for connection: xpc_connection_t) -> audit_token_t? {
        guard let fn = xpcConnectionGetAuditTokenFn else {
            return nil
        }
        var token = audit_token_t()
        fn(connection, &token)
        return token
    }

    static func pid(from token: audit_token_t) -> Int32 {
        Int32(bitPattern: token.val.5)
    }

    static func verify(
        connection: xpc_connection_t,
        config: SMCPeerVerificationConfig = defaultConfig
    ) -> SMCPeerVerificationDecision {
        guard let token = auditToken(for: connection) else {
            return .rejected(.auditTokenUnavailable)
        }
        return verify(auditToken: token, config: config)
    }

    static func verify(
        auditToken: audit_token_t,
        config: SMCPeerVerificationConfig = defaultConfig
    ) -> SMCPeerVerificationDecision {
        let peerPID = pid(from: auditToken)
        guard peerPID > 0 else {
            return .rejected(.invalidAuditToken)
        }

        var tokenCopy = auditToken
        let tokenData = withUnsafeBytes(of: &tokenCopy) { Data($0) }
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        var guestCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guestCode) == errSecSuccess,
              let guestCode else {
            return .rejected(.guestCodeLookupFailed)
        }

        var requirement: SecRequirement?
        let reqString = "identifier \"\(config.requiredAppIdentifier)\"" as CFString
        guard SecRequirementCreateWithString(reqString, [], &requirement) == errSecSuccess,
              let requirement else {
            return .rejected(.codeValidityFailed)
        }

        let meetsValidity = SecCodeCheckValidity(guestCode, [], requirement) == errSecSuccess
        let signingInfo = extractSigningInfo(for: guestCode)
        let snapshot = SMCPeerSigningSnapshot(
            auditTokenPID: peerPID,
            signingIdentifier: signingInfo.identifier,
            meetsCodeValidityRequirement: meetsValidity,
            leafCertificateSHA256: signingInfo.leafCertificateSHA256
        )
        return SMCPeerVerifierPolicy.evaluate(peer: snapshot, config: config)
    }

    private static func extractSigningInfo(
        for code: SecCode
    ) -> (identifier: String?, leafCertificateSHA256: Data?, isAdHoc: Bool) {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return (nil, nil, false)
        }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else {
            return (nil, nil, false)
        }

        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let codeFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = (codeFlags & adHocSignatureFlag) != 0

        var leafSHA256: Data?
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certs.first {
            let certData = SecCertificateCopyData(leaf) as Data
            leafSHA256 = Data(SHA256.hash(data: certData))
        }
        return (identifier, leafSHA256, isAdHoc)
    }
}

private struct LiveSMCHardwareBackend: SMCHardwareBackend {
    func getKeyInfoWithAttributes(_ key: String) -> SMCKeyInfo? {
        var type: UInt32 = 0
        var size: UInt8 = 0
        var attrs: UInt8 = 0
        let ok = key.withCString {
            purah_smc_get_key_info_with_attrs($0, &type, &size, &attrs) == 1
        }
        guard ok else { return nil }
        return SMCKeyInfo(type: type, size: size, attributes: attrs)
    }

    func readRaw(_ key: String, maxLength: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: maxLength)
        var outLength: UInt8 = 0
        let ok = key.withCString { keyPtr in
            buffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return false }
                return purah_smc_read_raw(keyPtr, base, UInt8(rawBuf.count), &outLength) == 1
            }
        }
        guard ok, outLength > 0 else { return nil }
        return Array(buffer.prefix(Int(outLength)))
    }

    func writeRaw(_ key: String, bytes: [UInt8]) -> Bool {
        key.withCString { keyPtr in
            bytes.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return false }
                return purah_smc_write_raw(keyPtr, base, UInt8(bytes.count)) == 1
            }
        }
    }

    func readNumber(_ key: String) -> Double? {
        var value = 0.0
        let ok = key.withCString { purah_smc_read_number($0, &value) == 1 }
        return ok ? value : nil
    }

    func getKeyCount() -> UInt32? {
        var count: UInt32 = 0
        return purah_smc_get_key_count(&count) == 1 ? count : nil
    }

    func getKeyAtIndex(_ index: UInt32) -> String? {
        var buf = [CChar](repeating: 0, count: 5)
        guard purah_smc_get_key_at_index(index, &buf, nil, nil) == 1 else { return nil }
        return buf.withUnsafeBufferPointer { ptr -> String in
            guard let base = ptr.baseAddress else { return "" }
            return String(cString: base)
        }
    }

    func readBatteryCurrentCapacity() -> Int? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = props?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return (dict["CurrentCapacity"] as? NSNumber)?.intValue
    }

    func requestIdleExit() {
        exit(0)
    }
}

private func sendWireReply(
    _ wireReply: SMCHelperWireReply,
    inResponseTo message: xpc_object_t,
    on peer: xpc_connection_t
) {
    guard let reply = xpc_dictionary_create_reply(message) else { return }
    if let payloadData = wireReply.payloadData {
        payloadData.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                xpc_dictionary_set_data(
                    reply,
                    SMCHelperConstants.xpcPayloadKey,
                    base,
                    rawBuf.count
                )
            }
        }
    }
    if let errorMessage = wireReply.errorMessage {
        errorMessage.withCString { cStr in
            xpc_dictionary_set_string(reply, SMCHelperConstants.xpcErrorKey, cStr)
        }
    }
    xpc_connection_send_message(peer, reply)
}

private final class PeerVerificationState: @unchecked Sendable {
    var verified: Bool
    init(verified: Bool) { self.verified = verified }
}

func startDaemon() -> Never {
    let daemonQueue = DispatchQueue(label: "com.rheatin.purah.smc-helper.daemon")
    let controller = SMCHardwareController(
        backend: LiveSMCHardwareBackend(),
        logSink: { message in
            helperLogger.info("\(message, privacy: .public)")
        }
    )
    helperLogger.notice("PurahSMCHelper started: \(controller.startupSummary, privacy: .public)")

    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)

    let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: daemonQueue)
    sigTermSource.setEventHandler {
        helperLogger.notice("Received SIGTERM; restoring SMC defaults and exiting")
        controller.restoreAllDefaults()
        exit(0)
    }
    sigTermSource.resume()

    let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: daemonQueue)
    sigIntSource.setEventHandler {
        helperLogger.notice("Received SIGINT; restoring SMC defaults and exiting")
        controller.restoreAllDefaults()
        exit(0)
    }
    sigIntSource.resume()

    let watchdogTimer = DispatchSource.makeTimerSource(queue: daemonQueue)
    watchdogTimer.schedule(deadline: .now() + 2, repeating: .seconds(2))
    watchdogTimer.setEventHandler {
        controller.runThermalAndHeartbeatWatchdog()
    }
    watchdogTimer.resume()

    let chargeTimer = DispatchSource.makeTimerSource(queue: daemonQueue)
    chargeTimer.schedule(deadline: .now() + 5, repeating: .seconds(5))
    chargeTimer.setEventHandler {
        controller.runChargeHysteresisTick()
    }
    chargeTimer.resume()

    let listener = xpc_connection_create_mach_service(
        SMCHelperConstants.machServiceName,
        daemonQueue,
        UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER)
    )

    xpc_connection_set_event_handler(listener) { event in
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        let peer = event
        let peerState = PeerVerificationState(verified: false)

        if let connectToken = PeerCodeVerifier.auditToken(for: peer),
           PeerCodeVerifier.pid(from: connectToken) > 0 {
            let decision = PeerCodeVerifier.verify(auditToken: connectToken)
            guard decision.isAllowed else {
                helperLogger.warning("Rejected unauthorized XPC peer on connect: \(String(describing: decision), privacy: .public)")
                xpc_connection_cancel(peer)
                return
            }
            peerState.verified = true
        }

        xpc_connection_set_target_queue(peer, daemonQueue)
        xpc_connection_set_event_handler(peer) { message in
            guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return }

            if !peerState.verified {
                let decision = PeerCodeVerifier.verify(connection: peer)
                guard decision.isAllowed else {
                    helperLogger.warning("Rejected unauthorized XPC peer on message: \(String(describing: decision), privacy: .public)")
                    if let reply = xpc_dictionary_create_reply(message) {
                        "Unauthorized XPC client.".withCString { cStr in
                            xpc_dictionary_set_string(reply, SMCHelperConstants.xpcErrorKey, cStr)
                        }
                        xpc_connection_send_message(peer, reply)
                    }
                    xpc_connection_cancel(peer)
                    return
                }
                peerState.verified = true
            }

            var length: Int = 0
            let rawData: Data?
            if let bytes = xpc_dictionary_get_data(message, SMCHelperConstants.xpcPayloadKey, &length),
               length > 0 {
                rawData = Data(bytes: bytes, count: length)
            } else {
                rawData = nil
            }

            let wireReply = controller.dispatchRawPayload(rawData)
            sendWireReply(wireReply, inResponseTo: message, on: peer)
        }
        xpc_connection_resume(peer)
    }
    xpc_connection_resume(listener)

    dispatchMain()
}

startDaemon()
