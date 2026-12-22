import Cocoa

// One open file description per MCP operation. Keep it across submissions,
// timeouts and reply capture. Do not unlink or replace a lock file in use.
final class SessionLock {
    static let busy = BridgeError("busy", "Skydive is reserved by another operation. Nothing was queued. Wait for it to finish. Only the original caller may continue a pending task with its run_id.")
    private let file: Int32
    private var marked = false

    struct Snapshot: Equatable {
        var held = false
        var marked = false
        var timestamp: TimeInterval = 0
        var inode: UInt64 = 0
    }

    static let preferredSubpath = "Library/Application Support/Jumpmaster"
    static let legacySubpath = "Library/Caches/skydive-mcp"

    private static func legacyActive(at folder: URL) -> Bool {
        for (name, checkSize) in [("composer.lock", true), ("approval.lock", false)] {
            let fd = open(folder.appending(path: name).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd < 0 { continue }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == getuid(),
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { continue }
            if checkSize && info.st_size > 0 { return true }
            var query = flock()
            query.l_type = Int16(F_RDLCK)
            query.l_whence = Int16(SEEK_SET)
            if fcntl(fd, F_GETLK, &query) == 0, query.l_type != F_UNLCK { return true }
        }
        return false
    }

    static func lockDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let legacy = home.appending(path: legacySubpath)
        if legacyActive(at: legacy) { return legacy }
        return home.appending(path: preferredSubpath)
    }

    private static var directory: URL { lockDirectory() }

    private static func metadata(_ fd: Int32) throws -> Snapshot {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
        else { throw BridgeError("lock", "Cannot verify the local Skydive lock.") }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return Snapshot(marked: info.st_size > 0, timestamp: modified, inode: info.st_ino)
    }

    // On Darwin F_GETLK observes the BSD exclusive flock without acquiring
    // a reader lock. No status call writes, clears a marker or prevents a writer.
    static func inspect() throws -> Snapshot {
        let fd = open(directory.appending(path: "composer.lock").path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return Snapshot() }
        guard fd >= 0 else { throw BridgeError("lock", "Cannot inspect the Skydive reservation.") }
        defer { close(fd) }
        var item = try metadata(fd)
        var query = flock()
        query.l_type = Int16(F_RDLCK)
        query.l_whence = Int16(SEEK_SET)
        guard fcntl(fd, F_GETLK, &query) == 0 else { throw BridgeError("lock", "Cannot check the Skydive owner.") }
        item.held = query.l_type != F_UNLCK
        return item
    }

    static func promptLock() throws -> Int32 {
        let folder = Self.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        // A first-ever reset also needs an existing inode for revalidation.
        let seed = open(folder.appending(path: "composer.lock").path, O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard seed >= 0 else { throw BridgeError("lock", "Cannot prepare the Skydive reservation.") }
        close(seed)
        let fd = open(folder.appending(path: "approval.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BridgeError("lock", "Cannot check for a pending reset.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw BridgeError("approval_pending", "A reset approval is already pending on this Mac.")
        }
        return fd
    }

    init(recovering: Snapshot? = nil) throws {
        let folder = Self.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let fd = open(folder.appending(path: "composer.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BridgeError("lock", "Cannot open the local Skydive lock.") }
        var adopted = false
        defer { if !adopted { close(fd) } }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Self.busy }
        let snapshot = try Self.metadata(fd)
        file = fd
        adopted = true
        if let recovering {
            guard !recovering.held, recovering == snapshot else { throw Self.busy }
            marked = snapshot.marked
            return
        }
        // If an owner died during a submission, the kernel freed its flock,
        // but Skydive may still be working. Never reclaim based on age alone.
        if snapshot.marked {
            for sample in 0...2 {
                if sample > 0 { try pause(0.4) }
                let c = Composer()
                if c.process == nil { continue }
                guard c.state.accessibility, !c.state.locked,
                      let stop = c.menuItem("Stop Skydive"), value(stop, "AXEnabled") == false,
                      c.state.activity == "idle" || (c.state.composer == "hidden" && c.menuItem("Show Composer") != nil)
                else { throw Self.busy }
            }
            guard ftruncate(fd, 0) == 0 else { throw BridgeError("lock", "Cannot reset the Skydive lock.") }
        }
        guard futimes(fd, nil) == 0 else { throw BridgeError("lock", "Cannot timestamp the reservation.") }
    }

    // A single byte, with no prompt, PID, run ID or account information.
    func submitting() throws {
        if marked { return }
        // Keep elapsed time anchored to acquisition, including setup and steering.
        var info = stat()
        guard fstat(file, &info) == 0, ftruncate(file, 1) == 0 else { throw BridgeError("lock", "Cannot reserve Skydive.") }
        var times = [info.st_atimespec, info.st_mtimespec]
        _ = futimens(file, &times)
        marked = true
    }

    func finish() {
        if marked { _ = ftruncate(file, 0) }
    }

    deinit { close(file) }
}

// Keep this structure independent of run IDs, prompts, OCR and the task store.
struct Reservation: Encodable {
    let status: String
    let owner_connected: Bool
    let possibly_orphaned: Bool
    let occupied_seconds: Int

    init(_ lock: SessionLock.Snapshot, activity: String, now: TimeInterval = Date().timeIntervalSince1970) {
        owner_connected = lock.held
        possibly_orphaned = !lock.held && lock.marked && ["working", "usage_paused"].contains(activity)
        if lock.held { status = "occupied" }
        else if possibly_orphaned { status = "orphaned" }
        else if lock.marked { status = "recovery_pending" }
        else { status = "free" }
        occupied_seconds = lock.held || possibly_orphaned ? max(0, Int(now - lock.timestamp)) : 0
    }
}
