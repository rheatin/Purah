// Sources/PurahCore/Diagnostics/CrashReporter.swift
import Foundation
import Darwin

/// Catches the crashes macOS does not give an app a chance to log.
///
/// Purah runs as a background accessory with no window to put a dialog in: when
/// it dies, the rails simply vanish and the user has no way to say what
/// happened. A `DiagnosticLogger` entry that survives the process is the
/// difference between "it stopped working" and a fixable report.
///
/// Scope is deliberately narrow. This records *that* a crash happened and where,
/// into a file the Diagnostics pane already knows how to read. It does not
/// symbolicate, upload, or phone home — a crash report is user data, and the
/// user decides whether to share it.
public enum CrashReporter {

    /// Maximum size of `crash-log.txt` before rotating to `crash-log.1.txt`.
    public static let maxLogFileBytes: Int64 = 256 * 1024

    private static let installed = Locked(false)
    nonisolated(unsafe) private static var signalLogPath: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalRotatedLogPath: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalLogSeparator: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalLogVersionAndPrefix: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalLogFooter: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalLogBuffer: UnsafeMutablePointer<CChar>?
    /// Allocated once in `install()`; the signal handler must not allocate.
    private static let signalLogBufferCapacity = 1024

    private static let crashLogURL: URL = {
        if PurahPluginFileStorage.isRunningTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-tests", isDirectory: true)
                .appendingPathComponent("crash-log.txt")
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("Purah", isDirectory: true)
            .appendingPathComponent("crash-log.txt")
    }()

    private static let rotatedCrashLogURL: URL = {
        crashLogURL.deletingLastPathComponent().appendingPathComponent("crash-log.1.txt")
    }()

    /// Minimal lock wrapper: signal handlers can run on any thread, and this
    /// type is touched from both the main actor and the handler.
    private final class Locked: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ initial: Bool) { value = initial }
        /// Returns false if it was already set, so installation stays idempotent.
        func setOnce() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if value { return false }
            value = true
            return true
        }
    }

    /// Installs the handlers. Safe to call more than once.
    public static func install() {
        guard installed.setOnce() else { return }

        NSSetUncaughtExceptionHandler { exception in
            let symbols = exception.callStackSymbols.prefix(30).joined(separator: "\n")
            CrashReporter.record(
                kind: "Uncaught exception",
                detail: "\(exception.name.rawValue): \(exception.reason ?? "no reason")",
                stack: symbols
            )
        }

        let logDirectory = crashLogURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        prepareSignalBuffersIfNeeded()

        // `sig` not `signal`: the loop variable would shadow the C `signal()`
        // function this line has to call.
        for sig in [SIGABRT, SIGILL, SIGSEGV, SIGFPE, SIGBUS, SIGTRAP] {
            // `signal` takes a C function pointer, which cannot capture. The
            // handler therefore only writes a generic entry: the timestamp and
            // signal number are available, the stack is not. A backtrace here
            // would need a sigaltstack and async-signal-safe unwinding, which
            // is more machinery than a background app's crash report is worth —
            // the macOS crash log in ~/Library/Logs/DiagnosticReports has the
            // full stack, and the footer points the reader at it.
            signal(sig, { caught in
                CrashReporter.writeSignalEntry(caught)
                // Restore default handling so the system still writes its own
                // crash report; without this the app would appear to hang.
                signal(caught, SIG_DFL)
                raise(caught)
            })
        }
    }

    private static func prepareSignalBuffersIfNeeded() {
        if signalLogPath == nil {
            signalLogPath = strdup(crashLogURL.path)
        }
        if signalRotatedLogPath == nil {
            signalRotatedLogPath = strdup(rotatedCrashLogURL.path)
        }
        if signalLogSeparator == nil {
            signalLogSeparator = strdup("────────────────────────────────────────\n")
        }
        if signalLogVersionAndPrefix == nil {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? PurahCore.version
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            signalLogVersionAndPrefix = strdup("  v\(version) (build \(build))\nFatal signal: ")
        }
        if signalLogFooter == nil {
            signalLogFooter = strdup("\n\nFull backtrace: see ~/Library/Logs/DiagnosticReports/Purah*.ips\n\n")
        }
        if signalLogBuffer == nil {
            signalLogBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: signalLogBufferCapacity)
        }
    }

    /// Formats Unix epoch seconds as UTC ISO-8601 (`YYYY-MM-DDTHH:MM:SSZ`) using
    /// pure integer arithmetic (Howard Hinnant's `civil_from_days`).
    /// Strictly async-signal-safe: zero heap allocations, no `gmtime_r`, no locks.
    @discardableResult
    internal static func formatUTCISO8601(
        epochSeconds: Int64,
        into buffer: UnsafeMutablePointer<CChar>,
        offset: Int,
        capacity: Int
    ) -> Int {
        guard offset + 20 < capacity else { return offset }
        let clamped = max(epochSeconds, 0)
        let secondsOfDay = clamped % 86_400
        let daysSinceEpoch = clamped / 86_400

        let hour = secondsOfDay / 3_600
        let minute = (secondsOfDay % 3_600) / 60
        let second = secondsOfDay % 60

        let z = daysSinceEpoch + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp + (mp < 10 ? 3 : -9)
        let year = y + (month <= 2 ? 1 : 0)

        var pos = offset
        @inline(__always)
        func putDigit(_ value: Int64) {
            buffer[pos] = CChar(48 + (value % 10))
            pos += 1
        }
        @inline(__always)
        func putASCII(_ ascii: UInt8) {
            buffer[pos] = CChar(bitPattern: ascii)
            pos += 1
        }

        putDigit(year / 1000)
        putDigit(year / 100)
        putDigit(year / 10)
        putDigit(year)
        putASCII(0x2D) // '-'
        putDigit(month / 10)
        putDigit(month)
        putASCII(0x2D) // '-'
        putDigit(day / 10)
        putDigit(day)
        putASCII(0x54) // 'T'
        putDigit(hour / 10)
        putDigit(hour)
        putASCII(0x3A) // ':'
        putDigit(minute / 10)
        putDigit(minute)
        putASCII(0x3A) // ':'
        putDigit(second / 10)
        putDigit(second)
        putASCII(0x5A) // 'Z'
        return pos
    }

    /// Convenience wrapper for unit tests verifying UTC ISO-8601 formatting.
    internal static func formatUTCISO8601String(epochSeconds: Int64) -> String {
        var bytes = [CChar](repeating: 0, count: 32)
        let written = bytes.withUnsafeMutableBufferPointer { ptr in
            formatUTCISO8601(
                epochSeconds: epochSeconds,
                into: ptr.baseAddress!,
                offset: 0,
                capacity: ptr.count
            )
        }
        return String(decoding: bytes.prefix(written).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Strictly async-signal-safe: no Swift String, formatter, FileManager,
    /// allocation, or Foundation call may run after a fatal signal. The paths,
    /// static fragments, and output buffer are prepared in `install()`; this
    /// only reads `time(nil)`, checks size with `fstat`, rotates via `rename`
    /// if needed, writes into the shared buffer, and closes.
    private static func writeSignalEntry(_ caught: Int32) {
        guard let path = signalLogPath,
              let rotatedPath = signalRotatedLogPath else { return }
        writeSignalEntry(
            caught,
            epochSeconds: Int64(time(nil)),
            logPath: path,
            rotatedPath: rotatedPath,
            maxBytes: maxLogFileBytes
        )
    }

    internal static func writeSignalEntry(
        _ caught: Int32,
        epochSeconds: Int64,
        logPath: UnsafePointer<CChar>,
        rotatedPath: UnsafePointer<CChar>,
        maxBytes: Int64 = maxLogFileBytes
    ) {
        prepareSignalBuffersIfNeeded()
        guard let separator = signalLogSeparator,
              let versionAndPrefix = signalLogVersionAndPrefix,
              let footer = signalLogFooter,
              let buffer = signalLogBuffer else { return }

        var fd = open(logPath, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }

        // Async-signal-safe size rotation using POSIX `fstat` + `rename`.
        var st = stat()
        if maxBytes > 0, fstat(fd, &st) == 0, st.st_size >= maxBytes {
            close(fd)
            _ = rename(logPath, rotatedPath)
            fd = open(logPath, O_WRONLY | O_APPEND | O_CREAT | O_TRUNC, 0o600)
            guard fd >= 0 else { return }
        }

        let capacity = signalLogBufferCapacity
        var length = 0

        @inline(__always)
        func appendCString(_ src: UnsafePointer<CChar>) {
            var index = 0
            while src[index] != 0 && length < capacity - 1 {
                buffer[length] = src[index]
                length += 1
                index += 1
            }
        }

        appendCString(separator)
        length = formatUTCISO8601(
            epochSeconds: epochSeconds,
            into: buffer,
            offset: length,
            capacity: capacity
        )
        appendCString(versionAndPrefix)

        // Any positive signal number, not just a fixed two digits.
        let value = Int64(max(caught, 0))
        var divisor: Int64 = 1
        while value / divisor >= 10 {
            divisor *= 10
        }
        while divisor > 0 && length < capacity - 1 {
            buffer[length] = CChar(48 + ((value / divisor) % 10))
            length += 1
            divisor /= 10
        }

        appendCString(footer)

        _ = write(fd, buffer, length)
        close(fd)
    }

    /// Appends one entry, rotating to `crash-log.1.txt` when the active log
    /// reaches `maxBytes`. Best-effort: if the disk write fails there is nothing
    /// useful left to do from inside a crash handler.
    static func record(
        kind: String,
        detail: String,
        stack: String,
        logURL: URL? = nil,
        rotatedURL: URL? = nil,
        maxBytes: Int64 = maxLogFileBytes
    ) {
        let timestamp = formatUTCISO8601String(epochSeconds: Int64(Date().timeIntervalSince1970))
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? PurahCore.version
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let entry = """
        ────────────────────────────────────────
        \(timestamp)  v\(version) (build \(build))
        \(kind): \(detail)
        \(stack)

        """

        guard let data = entry.data(using: .utf8) else { return }
        let url = logURL ?? crashLogURL
        let rotated = rotatedURL ?? url.deletingLastPathComponent().appendingPathComponent("crash-log.1.txt")
        let fm = FileManager.default
        try? fm.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )

        if maxBytes > 0,
           let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size >= maxBytes {
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
        }

        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The recorded crashes, newest last. Empty when none were recorded.
    public static func readLog() -> String? {
        guard let data = try? Data(contentsOf: crashLogURL),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    public static var logPath: String { crashLogURL.path }

    /// Clears the active and rotated crash logs. The Diagnostics pane offers
    /// this after the user has copied a report, so the next crash is unambiguous.
    public static func clearLog() {
        try? FileManager.default.removeItem(at: crashLogURL)
        try? FileManager.default.removeItem(at: rotatedCrashLogURL)
    }

    // MARK: - Diagnostics Support Helpers

    /// Standard macOS user crash reports directory (`~/Library/Logs/DiagnosticReports`).
    public static var diagnosticReportsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("DiagnosticReports", isDirectory: true)
    }

    /// Returns the most recently modified `Purah*.ips` file in `directory`, if any.
    public static func latestIPSReportURL(in directory: URL? = nil) -> URL? {
        let dir = directory ?? diagnosticReportsDirectory
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let candidates = contents.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix("Purah") && (name.hasSuffix(".ips") || name.hasSuffix(".ips.synced"))
        }

        return candidates.max { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhsDate < rhsDate
        }
    }

    /// Host CPU architecture label (`arm64` / `x86_64`).
    public static var hostArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    /// Builds a pre-filled GitHub issue URL containing Purah version/build,
    /// macOS version, CPU architecture, and instructions to paste the copied
    /// redacted diagnostic report.
    public static func gitHubIssueURL(
        appVersion: String? = nil,
        buildNumber: String? = nil,
        osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
        architecture: String = CrashReporter.hostArchitecture,
        hasCrashLog: Bool = false
    ) -> URL {
        let resolvedVersion = appVersion
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? PurahCore.version
        let resolvedBuild = buildNumber
            ?? (Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
            ?? "dev"

        let title = hasCrashLog
            ? "[Crash] Purah v\(resolvedVersion) (build \(resolvedBuild))"
            : "[Bug] Purah v\(resolvedVersion) (build \(resolvedBuild))"

        let body = """
        ### Environment
        - **Purah Version:** v\(resolvedVersion) (build \(resolvedBuild))
        - **macOS:** \(osVersion)
        - **Architecture:** \(architecture)
        - **Recorded Crash Log:** \(hasCrashLog ? "Yes (`crash-log.txt` present)" : "No")

        ### What happened
        <!-- Describe what you were doing right before the issue or crash occurred. -->

        ### Steps to reproduce
        1.
        2.

        ### Diagnostic Report
        <!-- The redacted diagnostic report has been copied to your clipboard. Press ⌘V below to paste it. -->
        ```
        (Paste copied diagnostic report here)
        ```
        """

        var components = URLComponents(string: "https://github.com/rheatin/Purah/issues/new")!
        components.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url ?? URL(string: "https://github.com/rheatin/Purah/issues/new")!
    }
}
