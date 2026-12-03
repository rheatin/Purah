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

    private static let installed = Locked(false)
    nonisolated(unsafe) private static var signalLogPath: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalLogHeader: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalLogFooter: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var signalLogBuffer: UnsafeMutablePointer<CChar>?
    /// Allocated once in `install()`; the signal handler must not allocate.
    private static let signalLogBufferCapacity = 1024
    private static let crashLogURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("Purah", isDirectory: true)
            .appendingPathComponent("crash-log.txt")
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
        if signalLogPath == nil {
            signalLogPath = strdup(crashLogURL.path)
        }
        if signalLogHeader == nil {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
            signalLogHeader = strdup(
                "────────────────────────────────────────\n" +
                "v\(version) (build \(build))\n" +
                "Fatal signal: "
            )
        }
        if signalLogFooter == nil {
            signalLogFooter = strdup("\n\nFull backtrace: see ~/Library/Logs/DiagnosticReports/Purah*.ips\n\n")
        }
        if signalLogBuffer == nil {
            signalLogBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: signalLogBufferCapacity)
        }

        // `sig` not `signal`: the loop variable would shadow the C `signal()`
        // function this line has to call.
        for sig in [SIGABRT, SIGILL, SIGSEGV, SIGFPE, SIGBUS, SIGTRAP] {
            // `signal` takes a C function pointer, which cannot capture. The
            // handler therefore only writes a generic entry: the signal number
            // is available, the stack is not. A backtrace here would need a
            // sigaltstack and async-signal-safe unwinding, which is more
            // machinery than a background app's crash report is worth — the
            // macOS crash log in ~/Library/Logs/DiagnosticReports has the full
            // stack, and `record` points the reader at it.
            signal(sig, { caught in
                CrashReporter.writeSignalEntry(caught)
                // Restore default handling so the system still writes its own
                // crash report; without this the app would appear to hang.
                signal(caught, SIG_DFL)
                raise(caught)
            })
        }
    }

    /// Strictly async-signal-safe: no Swift String, formatter, FileManager,
    /// allocation, or Foundation call may run after a fatal signal. The path,
    /// header/footer, and output buffer are prepared in `install()`; this only
    /// opens, writes into the shared buffer, and closes.
    private static func writeSignalEntry(_ caught: Int32) {
        guard let path = signalLogPath,
              let header = signalLogHeader,
              let footer = signalLogFooter,
              let buffer = signalLogBuffer else { return }
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }

        let capacity = signalLogBufferCapacity
        var length = 0
        var index = 0
        while header[index] != 0 && length < capacity - 1 {
            buffer[length] = header[index]
            length += 1
            index += 1
        }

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

        index = 0
        while footer[index] != 0 && length < capacity - 1 {
            buffer[length] = footer[index]
            length += 1
            index += 1
        }

        _ = write(fd, buffer, length)
        close(fd)
    }

    /// Appends one entry. Best-effort: if the disk write fails there is nothing
    /// useful left to do from inside a crash handler.
    static func record(kind: String, detail: String, stack: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let entry = """
        ────────────────────────────────────────
        \(timestamp)  v\(version) (build \(build))
        \(kind): \(detail)
        \(stack)

        """

        guard let data = entry.data(using: .utf8) else { return }
        let url = crashLogURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )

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

    /// Clears the log. The Diagnostics pane offers this after the user has
    /// copied a report, so the next crash is unambiguous.
    public static func clearLog() {
        try? FileManager.default.removeItem(at: crashLogURL)
    }
}
