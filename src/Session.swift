import Cocoa

// One open file description per MCP operation. Keep it across submissions,
// timeouts and reply capture. Do not unlink or replace a lock file in use.
final class SessionLock {
    static let busy = BridgeError("busy", "Skydive is reserved by another operation. Nothing was queued. Wait for it to finish. Only the original caller may continue a pending task with its run_id.")
    private let file: Int32
    private var marked = false

    init() throws {
        let folder = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appending(path: "skydive-mcp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let fd = open(folder.appending(path: "composer.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BridgeError("lock", "Cannot open the local Skydive lock.") }
        file = fd
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Self.busy }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
        else { throw BridgeError("lock", "Cannot verify the local Skydive lock.") }
        // If an owner died during a submission, the kernel freed its flock,
        // but Skydive may still be working. Never reclaim based on age alone.
        if info.st_size > 0 {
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
    }

    // A single byte, with no prompt, PID, run ID or account information.
    func submitting() throws {
        guard ftruncate(file, 1) == 0 else { throw BridgeError("lock", "Cannot reserve Skydive.") }
        marked = true
    }

    func finish() {
        if marked { _ = ftruncate(file, 0) }
    }

    deinit { close(file) }
}
