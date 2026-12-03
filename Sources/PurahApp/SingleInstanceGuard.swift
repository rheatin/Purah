// Sources/PurahApp/SingleInstanceGuard.swift
import AppKit
import Darwin

/// Enforces the single-instance application rule.
/// Guarantees that only one instance of Purah can run on the system at any time.
/// If a second instance attempts to launch, it immediately activates the existing instance and terminates.
public final class SingleInstanceGuard: @unchecked Sendable {
    public static let shared = SingleInstanceGuard()

    private var lockFileDescriptor: Int32 = -1

    public var currentLockDescriptor: Int32 {
        lockFileDescriptor
    }

    public init() {}

    /// Enforces the single instance rule.
    /// Returns true if this is the sole active instance.
    /// Returns false if an existing instance is already running (activates it and caller exits).
    @discardableResult
    public static func enforce() -> Bool {
        shared.acquireSingleInstanceLock()
    }

    public func acquireSingleInstanceLock(customLockURL: URL? = nil) -> Bool {
        if lockFileDescriptor >= 0 {
            return true
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let bundleId = Bundle.main.bundleIdentifier ?? "com.purah.Purah"
        let processName = ProcessInfo.processInfo.processName

        // Layer 1: Check running applications matching bundle identifier or process name
        let workspace = NSWorkspace.shared
        let runningApps = workspace.runningApplications

        if let existing = runningApps.first(where: { app in
            guard app.processIdentifier != currentPID else { return false }
            if let bId = app.bundleIdentifier, bId == bundleId { return true }
            if let name = app.localizedName, name.lowercased() == processName.lowercased() { return true }
            return false
        }) {
            // Bring existing instance to the front
            existing.activate()
            return false
        }

        // Layer 2: POSIX atomic kernel file lock (flock) in ~/Library/Application Support/Purah/purah.lock
        let lockFileURL: URL
        if let customLockURL {
            lockFileURL = customLockURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            let lockDir = appSupport.appendingPathComponent("Purah", isDirectory: true)
            try? FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true)
            lockFileURL = lockDir.appendingPathComponent("purah.lock")
        }

        let fd = openLockFile(at: lockFileURL.path)
        guard fd >= 0 else {
            return true
        }

        // Try to acquire an exclusive, non-blocking lock
        let lockResult = flock(fd, LOCK_EX | LOCK_NB)
        if lockResult != 0 {
            // Lock is held by another descriptor
            let recordedPID = (try? String(contentsOf: lockFileURL, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }

            if let existingPID = recordedPID, existingPID != currentPID {
                let killResult = kill(existingPID, 0)
                let killErrno = errno
                let isProvablyDead = existingPID > 0 && killResult != 0 && killErrno == ESRCH

                if !isProvablyDead {
                    // Alive (or we cannot prove it dead). Activate it when it is
                    // a genuine Purah instance, but never unlink its lock: an
                    // alive process still maps the inode, and removing the name
                    // would let a second instance create a fresh inode and run
                    // alongside it.
                    if killResult == 0,
                       let existingApp = NSRunningApplication(processIdentifier: existingPID),
                       !existingApp.isTerminated {
                        existingApp.activate()
                    }
                    close(fd)
                    return false
                }

                // Stale / Orphaned Lock Recovery:
                // The recorded PID is provably dead (ESRCH). An orphaned child
                // process can inherit the descriptor across fork/exec and keep
                // the old inode locked, so the name has to be detached and a
                // fresh inode created.
                unlink(lockFileURL.path)
                close(fd)

                let freshFd = openLockFile(at: lockFileURL.path)
                guard freshFd >= 0 else { return true }
                if flock(freshFd, LOCK_EX | LOCK_NB) == 0 {
                    recordLockAndPID(fd: freshFd, pid: currentPID)
                    return true
                }
                close(freshFd)
                return false
            }

            // Unreadable or invalid PID: cannot prove it dead, so keep the lock.
            close(fd)
            return false
        }

        // Lock successfully acquired: retain file descriptor and record PID
        recordLockAndPID(fd: fd, pid: currentPID)
        return true
    }

    private func openLockFile(at path: String) -> Int32 {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return -1 }
        let flags = fcntl(fd, F_GETFD)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC)
        }
        return fd
    }

    private func recordLockAndPID(fd: Int32, pid: pid_t) {
        self.lockFileDescriptor = fd
        ftruncate(fd, 0)
        let pidStr = "\(pid)\n"
        _ = pidStr.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
    }

    public func releaseLock() {
        if lockFileDescriptor >= 0 {
            flock(lockFileDescriptor, LOCK_UN)
            close(lockFileDescriptor)
            lockFileDescriptor = -1
        }
    }

    deinit {
        releaseLock()
    }
}
