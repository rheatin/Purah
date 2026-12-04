// Sources/PurahCore/Models/HexColor.swift
import Foundation

/// One hex-colour parser for the whole app.
///
/// The theme engine and the clipboard's colour capture both read the same
/// strings; two parsers meant a change to the accepted forms or the byte order
/// in one silently disagreed with the other.
public enum HexColor {

    public struct Components: Sendable, Equatable {
        public let red: Double
        public let green: Double
        public let blue: Double
        public let alpha: Double

        public init(red: Double, green: Double, blue: Double, alpha: Double) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }
    }

    @inline(__always)
    private static func asciiHexNibble(_ byte: UInt8) -> UInt64? {
        switch byte {
        case 0x30...0x39: return UInt64(byte - 0x30)      // '0'...'9'
        case 0x41...0x46: return UInt64(byte - 0x41 + 10) // 'A'...'F'
        case 0x61...0x66: return UInt64(byte - 0x61 + 10) // 'a'...'f'
        default: return nil
        }
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C
    }

    /// The ASCII hex digits of `value` when it is `RGB`, `RRGGBB` or `RRGGBBAA`,
    /// with or without a leading `#`.
    ///
    /// Guarantees `digits(s) != nil` if and only if `parse(s) != nil`.
    public static func digits(_ value: String) -> String? {
        let utf8 = value.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && isASCIIWhitespace(utf8[start]) {
            utf8.formIndex(after: &start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if isASCIIWhitespace(utf8[prev]) {
                end = prev
            } else {
                break
            }
        }
        if start < end && utf8[start] == 0x23 { // '#'
            utf8.formIndex(after: &start)
        }
        let count = utf8.distance(from: start, to: end)
        guard count == 3 || count == 6 || count == 8 else { return nil }
        var idx = start
        while idx < end {
            guard asciiHexNibble(utf8[idx]) != nil else { return nil }
            utf8.formIndex(after: &idx)
        }
        return String(decoding: utf8[start..<end], as: UTF8.self)
    }

    public static func parse(_ value: String) -> Components? {
        let utf8 = value.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && isASCIIWhitespace(utf8[start]) {
            utf8.formIndex(after: &start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if isASCIIWhitespace(utf8[prev]) {
                end = prev
            } else {
                break
            }
        }
        if start < end && utf8[start] == 0x23 { // '#'
            utf8.formIndex(after: &start)
        }
        let count = utf8.distance(from: start, to: end)
        guard count == 3 || count == 6 || count == 8 else { return nil }

        var raw: UInt64 = 0
        var idx = start
        while idx < end {
            guard let nibble = asciiHexNibble(utf8[idx]) else { return nil }
            raw = (raw << 4) | nibble
            utf8.formIndex(after: &idx)
        }

        switch count {
        case 3:
            let r = (raw >> 8 & 0xF) * 0x11
            let g = (raw >> 4 & 0xF) * 0x11
            let b = (raw & 0xF) * 0x11
            return Components(
                red: Double(r) / 255.0,
                green: Double(g) / 255.0,
                blue: Double(b) / 255.0,
                alpha: 1.0
            )
        case 6:
            return Components(
                red: Double(raw >> 16 & 0xFF) / 255.0,
                green: Double(raw >> 8 & 0xFF) / 255.0,
                blue: Double(raw & 0xFF) / 255.0,
                alpha: 1.0
            )
        case 8:
            return Components(
                red: Double(raw >> 24 & 0xFF) / 255.0,
                green: Double(raw >> 16 & 0xFF) / 255.0,
                blue: Double(raw >> 8 & 0xFF) / 255.0,
                alpha: Double(raw & 0xFF) / 255.0
            )
        default:
            return nil
        }
    }
}
