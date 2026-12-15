import Foundation

// A normal child process may inherit the caller's macOS permission identity.
// Launch a separate app instance through Launch Services. Only these two
// anonymous-after-open pipes connect it to this single stdio MCP session.
enum Connection {
    private static func transfer(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 32768)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { return }
            let sent = buffer.withUnsafeBytes { bytes in
                var offset = 0
                while offset < count {
                    let amount = write(destination, bytes.baseAddress!.advanced(by: offset), count - offset)
                    if amount < 0 && errno == EINTR { continue }
                    if amount <= 0 { return false }
                    offset += amount
                }
                return true
            }
            if !sent { return }
        }
    }

    static func run(checkOnly: Bool) throws {
        signal(SIGPIPE, SIG_IGN)
        let error = BridgeError("connection", "Could not open a private connection to Jumpmaster.")
        let folder = FileManager.default.temporaryDirectory.appending(path: "jumpmaster-mcp-" + UUID().uuidString)
        guard mkdir(folder.path, 0o700) == 0 else { throw error }
        let input = folder.appending(path: "input").path
        let output = folder.appending(path: "output").path
        var cleaned = false
        func cleanup() {
            if cleaned { return }
            unlink(input)
            unlink(output)
            rmdir(folder.path)
            cleaned = true
        }
        defer { cleanup() }
        guard mkfifo(input, 0o600) == 0, mkfifo(output, 0o600) == 0 else { throw error }
        // Hold both ends only until the app has connected. This allows Launch
        // Services to open the two named pipes in either order.
        let first = open(input, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        let second = open(output, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard first >= 0, second >= 0 else { throw error }
        let worker = Process()
        worker.executableURL = URL(filePath: "/usr/bin/open")
        worker.arguments = ["-gnW", "--stdin", input, "--stdout", output, "-a", Bundle.main.bundlePath, "--args", checkOnly ? "--check" : "--worker"]
        worker.standardInput = FileHandle.nullDevice
        worker.standardOutput = FileHandle.nullDevice
        try worker.run()
        var check = pollfd(fd: second, events: Int16(POLLIN), revents: 0)
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while poll(&check, 1, 100) <= 0 {
            guard worker.isRunning, ProcessInfo.processInfo.systemUptime < deadline else { throw error }
        }
        var ready: UInt8 = 0
        guard read(second, &ready, 1) == 1, ready == 10 else { throw error }
        let writer = open(input, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        let reader = open(output, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard writer >= 0, reader >= 0 else { throw error }
        cleanup()
        close(first)
        close(second)
        DispatchQueue.global(qos: .userInitiated).async {
            if !checkOnly { transfer(from: STDIN_FILENO, to: writer) }
            close(writer)
        }
        transfer(from: reader, to: STDOUT_FILENO)
        close(reader)
    }
}
