import Foundation
import CoreWLAN
import SystemConfiguration

public enum VitalsPingTarget: Codable, Sendable, Equatable, Hashable {
    case gateway
    case cloudflare
    case alidns

    public var fixedHost: String? {
        switch self {
        case .gateway: return nil
        case .cloudflare: return "1.1.1.1"
        case .alidns: return "223.5.5.5"
        }
    }
}

public enum VitalsPingHostValidator: Sendable {
    public static let maxByteLength = 128

    public static func sanitize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= maxByteLength,
              !trimmed.hasPrefix("-") else {
            return nil
        }
        for byte in trimmed.utf8 {
            let isUpper = byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")
            let isLower = byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")
            let isDigit = byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
            let isAllowedPunctuation = byte == UInt8(ascii: ".") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-")
            guard isUpper || isLower || isDigit || isAllowedPunctuation else {
                return nil
            }
        }
        return trimmed
    }
}

public enum VitalsPublicIPError: Error, Sendable, Equatable {
    case invalidResponse
    case httpError(Int)
}

public struct VitalsPublicIPFetcher: Sendable {
    public static let endpoint = URL(string: "https://api.ipify.org")!
    public static let timeoutSeconds: TimeInterval = 4.0

    private let loader: @Sendable (URL) async throws -> String

    public init(loader: @escaping @Sendable (URL) async throws -> String) {
        self.loader = loader
    }

    public static let live = VitalsPublicIPFetcher { url in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw VitalsPublicIPError.httpError(http.statusCode)
        }
        guard let raw = String(data: data, encoding: .utf8) else {
            throw VitalsPublicIPError.invalidResponse
        }
        return raw
    }

    public func fetch() async throws -> String {
        let raw = try await loader(Self.endpoint)
        guard let sanitized = VitalsPingHostValidator.sanitize(raw) else {
            throw VitalsPublicIPError.invalidResponse
        }
        return sanitized
    }
}

public struct VitalsWiFiInfo: Sendable, Equatable {
    public var ssid: String
    public var rssi: Int
    public var transmitRateMbps: Double
    public var channel: Int
    public var band: String
    public var latencyMs: Double?
    public var packetLossPercent: Double?

    public init(
        ssid: String = "",
        rssi: Int = 0,
        transmitRateMbps: Double = 0,
        channel: Int = 0,
        band: String = "",
        latencyMs: Double? = nil,
        packetLossPercent: Double? = nil
    ) {
        self.ssid = ssid
        self.rssi = rssi
        self.transmitRateMbps = transmitRateMbps
        self.channel = channel
        self.band = band
        self.latencyMs = latencyMs
        self.packetLossPercent = packetLossPercent
    }
}

/// Wi-Fi link facts and a light reachability probe.
///
/// The link facts come from CoreWLAN on demand. The probe is three ICMP
/// echoes every five seconds while the drawer is visible; it runs off the
/// main actor so a slow or unreachable network never stalls a frame.
@MainActor
public final class VitalsWiFiService {
    public static let shared = VitalsWiFiService()

    public private(set) var info = VitalsWiFiInfo()
    public private(set) var pingTarget: VitalsPingTarget = .cloudflare

    private var pingTask: Task<Void, Never>?
    private var pingGeneration: UInt64 = 0

    public func setPingTarget(_ target: VitalsPingTarget) {
        guard pingTarget != target else { return }
        pingTarget = target
        info.latencyMs = nil
        info.packetLossPercent = nil
        if pingTask != nil {
            stop()
            start()
        }
    }

    public func start() {
        guard pingTask == nil else { return }
        pingGeneration &+= 1
        let generation = pingGeneration
        pingTask = Task { [weak self] in
            // CoreWLAN queries cross XPC to airportd; fetch off MainActor so
            // opening the Vitals drawer never blocks a UI frame.
            let initialLink = await Task.detached(priority: .utility) {
                Self.readCurrentLink()
            }.value
            guard !Task.isCancelled, let self, self.pingGeneration == generation else { return }
            self.applyLinkReading(initialLink)

            while !Task.isCancelled {
                await self.pingOnce(generation: generation)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    public func stop() {
        pingGeneration &+= 1
        pingTask?.cancel()
        pingTask = nil
    }

    public nonisolated static func readCurrentLink() -> VitalsWiFiLinkReading {
        guard let interface = CWWiFiClient.shared().interface() else {
            return VitalsWiFiLinkReading()
        }
        let ssid = interface.ssid() ?? ""
        let rssi = interface.rssiValue()
        let transmitRateMbps = interface.transmitRate()
        let channelNumber: Int
        let band: String
        if let channel = interface.wlanChannel() {
            channelNumber = channel.channelNumber
            switch channel.channelBand {
            case .band2GHz: band = "2.4 GHz"
            case .band5GHz: band = "5 GHz"
            case .band6GHz: band = "6 GHz"
            default: band = ""
            }
        } else {
            channelNumber = 0
            band = ""
        }
        return VitalsWiFiLinkReading(
            ssid: ssid,
            rssi: rssi,
            transmitRateMbps: transmitRateMbps,
            channel: channelNumber,
            band: band
        )
    }

    public func applyLinkReading(_ reading: VitalsWiFiLinkReading) {
        info.ssid = reading.ssid
        info.rssi = reading.rssi
        info.transmitRateMbps = reading.transmitRateMbps
        info.channel = reading.channel
        info.band = reading.band
    }

    public func refreshLink() {
        applyLinkReading(Self.readCurrentLink())
    }

    public nonisolated static func defaultIPv4Gateway() -> String? {
        guard let raw = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let router = raw["Router"] as? String else {
            return nil
        }
        return VitalsPingHostValidator.sanitize(router)
    }

    public nonisolated static func resolveHost(
        for target: VitalsPingTarget,
        gatewayResolver: () -> String? = defaultIPv4Gateway
    ) -> String? {
        switch target {
        case .gateway:
            return gatewayResolver().flatMap(VitalsPingHostValidator.sanitize)
        case .cloudflare:
            return "1.1.1.1"
        case .alidns:
            return "223.5.5.5"
        }
    }

    private func pingOnce(generation: UInt64) async {
        guard !Task.isCancelled, pingGeneration == generation else { return }
        let target = pingTarget
        let result = await Task.detached(priority: .utility) {
            guard let host = Self.resolveHost(for: target) else {
                return (latency: Double?.none, loss: Double?.none)
            }
            return Self.runPing(host: host)
        }.value
        guard !Task.isCancelled, pingGeneration == generation else { return }
        info.latencyMs = result.latency
        info.packetLossPercent = result.loss
    }

    private nonisolated static func runPing(host: String) -> (latency: Double?, loss: Double?) {
        guard let safeHost = VitalsPingHostValidator.sanitize(host) else {
            return (nil, nil)
        }
        let process = Process()
        if safeHost.contains(":") {
            process.executableURL = URL(fileURLWithPath: "/sbin/ping6")
            process.arguments = ["-c", "3", "-i", "0.2", safeHost]
        } else {
            process.executableURL = URL(fileURLWithPath: "/sbin/ping")
            process.arguments = ["-c", "3", "-W", "1000", "-t", "2", safeHost]
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (nil, nil)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""

        var latency: Double?
        if let range = output.range(of: "round-trip min/avg/max") {
            let tail = output[range.upperBound...]
            if let equals = tail.firstIndex(of: "=") {
                let numbers = tail[tail.index(after: equals)...]
                    .split(whereSeparator: { $0 == "/" || $0 == " " })
                    .compactMap { Double($0) }
                if numbers.count >= 2 {
                    latency = numbers[1]
                }
            }
        }

        var loss: Double?
        if let range = output.range(of: "packet loss") {
            let head = output[..<range.lowerBound]
            let tokens = head.split(whereSeparator: { $0 == "," || $0 == " " })
            if let token = tokens.last(where: { $0.hasSuffix("%") }),
               let value = Double(token.dropLast()) {
                loss = value
            }
        }
        return (latency, loss)
    }
}
