import Cocoa

@main enum HardeningCheck {
    static func main() throws {
        // 1. Bounded pre-order walk: depth cap, node cap, cycle safety, diamond dedup.
        let tree: [String: [String]] = [
            "root": ["a", "b", "c"],
            "a": ["a1", "a2"],
            "a1": ["root"],
            "a2": ["shared"],
            "b": ["b", "shared"],
            "c": ["c1", "c2"],
            "shared": ["s1"]
        ]
        let order = walkBounded("root", depth: 10, maxNodes: 64) { tree[$0] ?? [] }
        precondition(order == ["root", "a", "a1", "a2", "shared", "s1", "b", "c", "c1", "c2"],
                     "Unexpected walk order: \(order)")
        precondition(walkBounded("root", depth: 0, maxNodes: 64) { tree[$0] ?? [] } == ["root"])
        precondition(walkBounded("root", depth: -3, maxNodes: 64) { tree[$0] ?? [] } == ["root"])
        precondition(walkBounded("root", depth: 10, maxNodes: 0) { tree[$0] ?? [] }.isEmpty)
        precondition(walkBounded("root", depth: 10, maxNodes: 4) { tree[$0] ?? [] } == ["root", "a", "b", "c"])

        var calls = 0
        let wide = walkBounded(0, depth: 5, maxNodes: 5) { node in
            calls += 1
            return node == 0 ? Array(1...500) : []
        }
        precondition(wide == [0, 1, 2, 3, 4] && calls == 1, "Wide walk did not respect node budget")

        // 2. Tolerant pointer equality for fractional scaling and trackpad jitter.
        let base = CGPoint(x: 100, y: 200)
        precondition(Dismiss.pointerMatches(base, base))
        precondition(Dismiss.pointerMatches(base, CGPoint(x: 101.0, y: 201.0)))
        precondition(Dismiss.pointerMatches(base, CGPoint(x: 101.5, y: 200.0)))
        precondition(!Dismiss.pointerMatches(base, CGPoint(x: 101.51, y: 200.0)))
        precondition(!Dismiss.pointerMatches(base, CGPoint(x: 101.2, y: 201.2)))
        precondition(!Dismiss.pointerMatches(base, CGPoint(x: CGFloat.nan, y: 200.0)))
        precondition(!Dismiss.pointerMatches(base, CGPoint(x: CGFloat.infinity, y: 200.0)))

        // 3. Non-purgeable lock directory resolution with legacy fallback.
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appending(path: "jumpmaster-lock-check-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempHome) }
        let preferred = tempHome.appending(path: SessionLock.preferredSubpath)
        let legacy = tempHome.appending(path: SessionLock.legacySubpath)
        precondition(SessionLock.lockDirectory(home: tempHome).standardizedFileURL == preferred.standardizedFileURL)

        try fm.createDirectory(at: legacy, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let legacyComposer = legacy.appending(path: "composer.lock")
        try Data().write(to: legacyComposer)
        precondition(SessionLock.lockDirectory(home: tempHome).standardizedFileURL == preferred.standardizedFileURL,
                     "Idle empty legacy lock should migrate to Application Support")

        try Data([1]).write(to: legacyComposer)
        precondition(SessionLock.lockDirectory(home: tempHome).standardizedFileURL == legacy.standardizedFileURL,
                     "Marked legacy lock must stay honored until recovered")
        try Data().write(to: legacyComposer)

        // Verify a legacy lock actively held by another process keeps using legacy.
        let readyPipe = Pipe()
        let releasePipe = Pipe()
        let holder = Process()
        holder.executableURL = URL(filePath: "/usr/bin/python3")
        holder.arguments = ["-c", """
        import fcntl, os, sys
        fd = os.open(sys.argv[1], os.O_RDWR)
        fcntl.flock(fd, fcntl.LOCK_EX)
        sys.stdout.write("locked\\n")
        sys.stdout.flush()
        sys.stdin.read(1)
        """, legacyComposer.path]
        holder.standardOutput = readyPipe
        holder.standardInput = releasePipe
        try holder.run()
        let ready = readyPipe.fileHandleForReading.readData(ofLength: 7)
        precondition(String(decoding: ready, as: UTF8.self) == "locked\n")
        precondition(SessionLock.lockDirectory(home: tempHome).standardizedFileURL == legacy.standardizedFileURL,
                     "Actively held legacy lock must remain respected")
        releasePipe.fileHandleForWriting.write(Data([10]))
        try releasePipe.fileHandleForWriting.close()
        holder.waitUntilExit()
        precondition(SessionLock.lockDirectory(home: tempHome).standardizedFileURL == preferred.standardizedFileURL,
                     "Released empty legacy lock should migrate to Application Support")

        // Symlinked legacy lock must never redirect directory selection.
        try fm.removeItem(at: legacyComposer)
        let target = tempHome.appending(path: "outside.lock")
        try Data([1]).write(to: target)
        try fm.createSymbolicLink(at: legacyComposer, withDestinationURL: target)
        precondition(SessionLock.lockDirectory(home: tempHome).standardizedFileURL == preferred.standardizedFileURL,
                     "Symlinked legacy lock must be ignored")

        print("Verified bounded AX walk, tolerant pointer equality and lock directory resolution.")
    }
}
