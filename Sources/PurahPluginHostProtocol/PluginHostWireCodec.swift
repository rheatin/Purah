// Sources/PurahPluginHostProtocol/PluginHostWireCodec.swift
import Foundation

public enum PluginHostWireLimits: Sendable {
    /// 4-byte big-endian UInt32 length header.
    public static let headerBytes: Int = 4
    /// Hard upper bound (4 MiB) on a single IPC JSON frame to prevent OOM.
    public static let maxFrameBytes: Int = 4 * 1024 * 1024
}

public enum PluginHostWireError: Error, LocalizedError, Equatable, Sendable {
    case emptyFrame
    case frameTooLarge(size: Int, max: Int)
    case truncatedFrame
    case invalidJSON(String)
    case endOfStream

    public var errorDescription: String? {
        switch self {
        case .emptyFrame:
            return "IPC frame length was zero."
        case .frameTooLarge(let size, let max):
            return "IPC frame size \(size) bytes exceeded maximum limit of \(max) bytes."
        case .truncatedFrame:
            return "IPC frame ended before all expected bytes were received."
        case .invalidJSON(let detail):
            return "Failed to decode IPC JSON payload: \(detail)"
        case .endOfStream:
            return "IPC stream closed (EOF)."
        }
    }
}

/// Length-prefixed binary wire codec (`[4-byte big-endian UInt32 length][UTF-8 JSON payload]`).
public enum PluginHostWireCodec: Sendable {
    public static func encodeFrame<T: Encodable>(_ value: T) throws -> Data {
        let payload = try JSONEncoder().encode(value)
        guard !payload.isEmpty else {
            throw PluginHostWireError.emptyFrame
        }
        guard payload.count <= PluginHostWireLimits.maxFrameBytes else {
            throw PluginHostWireError.frameTooLarge(
                size: payload.count,
                max: PluginHostWireLimits.maxFrameBytes
            )
        }
        var lengthBigEndian = UInt32(payload.count).bigEndian
        var frame = Data(capacity: PluginHostWireLimits.headerBytes + payload.count)
        withUnsafeBytes(of: &lengthBigEndian) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    public static func decodeFrame<T: Decodable>(
        _ type: T.Type,
        from data: Data
    ) throws -> (value: T, consumedBytes: Int) {
        guard data.count >= PluginHostWireLimits.headerBytes else {
            throw PluginHostWireError.truncatedFrame
        }
        let length = readLengthHeader(from: data)
        guard length > 0 else {
            throw PluginHostWireError.emptyFrame
        }
        guard length <= PluginHostWireLimits.maxFrameBytes else {
            throw PluginHostWireError.frameTooLarge(
                size: length,
                max: PluginHostWireLimits.maxFrameBytes
            )
        }
        let totalBytes = PluginHostWireLimits.headerBytes + length
        guard data.count >= totalBytes else {
            throw PluginHostWireError.truncatedFrame
        }
        let payload = data.subdata(in: PluginHostWireLimits.headerBytes..<totalBytes)
        let decoded = try decodeMessage(type, from: payload)
        return (decoded, totalBytes)
    }

    public static func decodeMessage<T: Decodable>(_ type: T.Type, from payload: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: payload)
        } catch {
            throw PluginHostWireError.invalidJSON(error.localizedDescription)
        }
    }

    public static func readNextFrame(from handle: FileHandle) throws -> Data {
        let header = try readExact(count: PluginHostWireLimits.headerBytes, from: handle, allowCleanEOFAtStart: true)
        let length = readLengthHeader(from: header)
        guard length > 0 else {
            throw PluginHostWireError.emptyFrame
        }
        guard length <= PluginHostWireLimits.maxFrameBytes else {
            throw PluginHostWireError.frameTooLarge(
                size: length,
                max: PluginHostWireLimits.maxFrameBytes
            )
        }
        return try readExact(count: length, from: handle, allowCleanEOFAtStart: false)
    }

    public static func writeFrame(_ framedData: Data, to handle: FileHandle) throws {
        try handle.write(contentsOf: framedData)
    }

    static func readLengthHeader(from data: Data) -> Int {
        let start = data.startIndex
        let b0 = UInt32(data[start]) << 24
        let b1 = UInt32(data[data.index(start, offsetBy: 1)]) << 16
        let b2 = UInt32(data[data.index(start, offsetBy: 2)]) << 8
        let b3 = UInt32(data[data.index(start, offsetBy: 3)])
        return Int(b0 | b1 | b2 | b3)
    }

    private static func readExact(
        count: Int,
        from handle: FileHandle,
        allowCleanEOFAtStart: Bool
    ) throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let remaining = count - buffer.count
            guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else {
                if allowCleanEOFAtStart && buffer.isEmpty {
                    throw PluginHostWireError.endOfStream
                }
                throw PluginHostWireError.truncatedFrame
            }
            buffer.append(chunk)
        }
        return buffer
    }
}

/// Incremental byte-stream frame accumulator for asynchronous pipe reads.
public struct PluginHostFrameAccumulator: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        buffer.append(chunk)
    }

    public var bufferedByteCount: Int {
        buffer.count
    }

    /// Pops the next complete raw JSON payload frame, or returns `nil` when more bytes are needed.
    public mutating func popNextPayload() throws -> Data? {
        guard buffer.count >= PluginHostWireLimits.headerBytes else {
            return nil
        }
        let length = PluginHostWireCodec.readLengthHeader(from: buffer)
        guard length > 0 else {
            throw PluginHostWireError.emptyFrame
        }
        guard length <= PluginHostWireLimits.maxFrameBytes else {
            throw PluginHostWireError.frameTooLarge(
                size: length,
                max: PluginHostWireLimits.maxFrameBytes
            )
        }
        let total = PluginHostWireLimits.headerBytes + length
        guard buffer.count >= total else {
            return nil
        }
        let start = buffer.index(buffer.startIndex, offsetBy: PluginHostWireLimits.headerBytes)
        let end = buffer.index(buffer.startIndex, offsetBy: total)
        let payload = Data(buffer[start..<end])
        buffer.removeSubrange(buffer.startIndex..<end)
        return payload
    }
}
