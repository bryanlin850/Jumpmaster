import Cocoa

// Skydive draws an entire display in one window. Its per-drawing erase
// button only exists on hover. Never post a click to a screen coordinate.
@MainActor enum Dismiss {
    private static let changed = BridgeError("stale_message", "The reply is missing or changed. Use jumpmaster_read for fresh message IDs.")
    private static let uncertain = BridgeError("ambiguous_message", "Could not identify one Skydive erase button for this reply. Nothing was pressed.")
    private static let moved = BridgeError("pointer_busy", "Pointer input changed. No erase button was pressed.")
    private static let unconfirmed = BridgeError("dismiss_unconfirmed", "Erase was pressed once. Check jumpmaster_read before taking any further action.")

    private static func idle(_ pid: pid_t) throws {
        let current = Composer()
        guard current.process?.processIdentifier == pid else { throw changed }
        _ = try current.idleControls()
        guard current.state.screenRecording else {
            throw BridgeError("screen_recording_required", "Allow Screen Recording to identify the Skydive drawing.")
        }
    }

    static func pointerMatches(_ a: CGPoint, _ b: CGPoint, tolerance: CGFloat = 1.5) -> Bool {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return false }
        return hypot(a.x - b.x, a.y - b.y) <= tolerance
    }

    private static func pointer() throws -> CGPoint {
        guard let point = CGEvent(source: nil)?.location,
              !CGEventSource.buttonState(.combinedSessionState, button: .left),
              !CGEventSource.buttonState(.combinedSessionState, button: .right),
              !CGEventSource.buttonState(.combinedSessionState, button: .center) else { throw moved }
        return point
    }

    private static func button(_ pid: pid_t, _ target: Reply, _ others: [Reply]) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let windows: [AXUIElement] = value(app, "AXWindows") else { throw uncertain }
        let buttons = windows.flatMap { walk($0, depth: 3) }.filter {
            value($0, "AXRole") == "AXButton" && value($0, "AXDescription") == "Erase this drawing"
        }
        guard buttons.count == 1, let item = buttons.first, value(item, "AXEnabled") == true,
              let position: AXValue = value(item, "AXPosition"), let size: AXValue = value(item, "AXSize")
              else { throw uncertain }
        var origin = CGPoint.zero, dimensions = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &dimensions),
              (16...32).contains(dimensions.width), (16...32).contains(dimensions.height) else { throw uncertain }
        let center = CGPoint(x: origin.x + dimensions.width/2, y: origin.y + dimensions.height/2)
        guard target.acceptsButton(at: center), !others.contains(where: { $0.acceptsButton(at: center) }) else { throw uncertain }
        return item
    }

    private static func erase(_ pid: pid_t, _ reply: Reply, _ others: [Reply]) async throws {
        let start = try pointer()
        var at = start
        defer {
            // Do not fight the user if they took the pointer during the check.
            if at != start, let current = try? pointer(), pointerMatches(current, at) {
                CGWarpMouseCursorPosition(start)
            }
        }
        var candidate: AXUIElement?
        guard reply.boxes.count <= 32 else { throw uncertain }
        for box in reply.boxes {
            try Task.checkCancellation()
            guard pointerMatches(try pointer(), at) else { throw moved }
            let point = CGPoint(x: box.midX.rounded(), y: box.midY.rounded())
            guard !others.contains(where: { $0.boxes.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(point) }) })
                else { throw uncertain }
            guard CGWarpMouseCursorPosition(point) == .success else { throw moved }
            at = point
            try await Task.sleep(for: .milliseconds(candidate == nil ? 300 : 135))
            guard pointerMatches(try pointer(), at) else { throw moved }
            let item = try button(pid, reply, others)
            if let candidate, !CFEqual(item, candidate) { throw uncertain }
            candidate = item
        }
        let check = try await readOverlays(pid: pid, images: false).flatMap(\.messages)
        guard check.filter({ $0.message_id == reply.message_id }).count == 1 else { throw changed }
        try idle(pid)
        let final = try button(pid, reply, others)
        guard let candidate, CFEqual(candidate, final) else { throw uncertain }
        try Task.checkCancellation()
        guard pointerMatches(try pointer(), at) else { throw moved }
        try press(final)
    }

    static func one(_ id: String) async throws -> Result {
        guard let pid = Composer().process?.processIdentifier else { throw changed }
        try idle(pid)
        let before = try await readOverlays(pid: pid, images: false).flatMap(\.messages)
        let matches = before.filter { $0.message_id == id }
        guard matches.count == 1, let target = matches.first else { throw changed }
        let others = before.filter { $0.message_id != id }
        try idle(pid)
        try await erase(pid, target, others)
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(250))
            guard let after = try? await readOverlays(pid: pid, images: false) else { continue }
            let text = after.flatMap(\.lines).sorted()
            if text == others.flatMap(\.lines).sorted() {
                let current = Composer()
                guard current.process?.processIdentifier == pid, current.state.composer == "text" else { throw unconfirmed }
                return Result(state: current.state, outcome: "dismissed", message_id: id)
            }
        }
        throw unconfirmed
    }
}
