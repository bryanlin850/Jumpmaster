import Cocoa

struct BridgeError: Error, Codable {
    let code: String
    let message: String
    init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

let appID = "com.openai.sky.dive"
#if JUMPMASTER_NATIVE
let permissionOwner = "Jumpmaster.app"
#else
let permissionOwner = "the MCP host"
#endif
let home = FileManager.default.homeDirectoryForCurrentUser
let locations = [
    home.appending(path: ".codex/skydive/Skydive.app"),
    URL(filePath: "/Applications/ChatGPT.app/Contents/Resources/Skydive.app"),
    URL(filePath: "/Applications/Codex.app/Contents/Resources/Skydive.app"),
    URL(filePath: "/Applications/Skydive.app")
]

private func app() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: appID).first { !$0.isTerminated }
}

func value<T>(_ element: AXUIElement, _ key: String) -> T? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &ref) == .success else { return nil }
    return ref as? T
}

private func children(_ element: AXUIElement) -> [AXUIElement] {
    value(element, "AXChildren") ?? []
}

private struct AXElementKey: Hashable {
    let element: AXUIElement

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    static func == (lhs: AXElementKey, rhs: AXElementKey) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

func walkBounded<Node: Hashable>(_ root: Node, depth: Int = 10, maxNodes: Int = 512,
                                 children: (Node) -> [Node]) -> [Node] {
    guard maxNodes > 0 else { return [] }
    var result: [Node] = []
    var visited: Set<Node> = [root]
    var stack: [(Node, Int)] = [(root, max(0, depth))]
    while let (node, remaining) = stack.popLast() {
        result.append(node)
        guard result.count < maxNodes, remaining > 0, visited.count < maxNodes else { continue }
        var batch: [Node] = []
        for child in children(node) {
            guard visited.count < maxNodes else { break }
            if visited.insert(child).inserted { batch.append(child) }
        }
        for child in batch.reversed() { stack.append((child, remaining - 1)) }
    }
    return result
}

func walk(_ element: AXUIElement, depth: Int = 10, maxNodes: Int = 512) -> [AXUIElement] {
    walkBounded(AXElementKey(element: element), depth: depth, maxNodes: maxNodes) {
        children($0.element).map(AXElementKey.init(element:))
    }.map(\.element)
}

func press(_ element: AXUIElement?) throws {
    guard let element, value(element, "AXEnabled") != false,
          AXUIElementPerformAction(element, "AXPress" as CFString) == .success else {
        throw BridgeError("control_unavailable", "Skydive did not accept the menu or button press.")
    }
}

// The launcher is a nonactivating panel. Even when another app is frontmost,
// deliver only to Skydive's PID, and never fall back to system-wide keystrokes.
private enum Key: CGKeyCode { case space = 49, delete = 51, enter = 36 }

private func send(_ key: Key, to process: NSRunningApplication) throws {
    guard !process.isTerminated, process.bundleIdentifier == appID,
          let source = CGEventSource(stateID: .privateState),
          let down = CGEvent(keyboardEventSource: source, virtualKey: key.rawValue, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: key.rawValue, keyDown: false) else {
        throw BridgeError("input_unavailable", "Could not create a Skydive keyboard event.")
    }
    down.flags = []
    up.flags = []
    down.postToPid(process.processIdentifier)
    usleep(25000)
    up.postToPid(process.processIdentifier)
}

struct State: Codable {
    let installed: Bool
    let version: String?
    let running: Bool
    let accessibility: Bool
    let screenRecording: Bool
    let locked: Bool
    let composer: String
    let activity: String
    let hasDraft: Bool
    let focused: Bool
    let notices: [String]
}

struct Composer {
    let process: NSRunningApplication?
    let state: State
    let editor: AXUIElement?
    let stop: AXUIElement?
    let session: [AXUIElement]
    let draft: String?
    let placeholderVisible: Bool

    init(metadataOnly: Bool = false) {
        let proc = app()
        process = proc
        let bundle = (proc?.bundleURL.map { [$0] } ?? locations)
            .compactMap { Bundle(url: $0) }.first { $0.bundleIdentifier == appID }
        let ax = AXIsProcessTrusted()
        let screen = CGPreflightScreenCaptureAccess()
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        var nodes: [AXUIElement] = []
        var menu: [AXUIElement] = []
        var mode = proc == nil ? "not_running" : "hidden"
        if let proc, ax {
            let root = AXUIElementCreateApplication(proc.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 1.5)
            let windows: [AXUIElement]? = value(root, "AXWindows")
            if windows == nil { mode = "unavailable" }
            let panels = windows?.filter { value($0, "AXTitle") == "Skydive Launcher" } ?? []
            if !panels.isEmpty {
                mode = "unrecognized"
                if panels.count == 1 { nodes = walk(panels[0]) }
            }
            if let bar: AXUIElement = value(root, "AXMenuBar"),
               let item = children(bar).first(where: { value($0, "AXTitle") == "Session" }) {
                menu = walk(item, depth: 2)
            }
        } else if !ax { mode = "permission_required" }
        session = menu
        var fields: [AXUIElement] = []
        var buttons: [(name: String, node: AXUIElement)] = []
        var working = false
        var usagePause = false
        var placeholder = false
        var notices: [String] = []
        for node in nodes {
            let role: String = value(node, "AXRole") ?? ""
            let label: String = value(node, "AXDescription") ?? ""
            if role == "AXTextArea", label == "Instructions" { fields.append(node) }
            if role == "AXButton", !label.isEmpty { buttons.append((label, node)) }
            if label == "Working" { working = true }
            if label == "Usage", let text: String = value(node, "AXValue"),
               text.localizedCaseInsensitiveContains("paused") { usagePause = true }
            if metadataOnly { continue }
            if role == "AXStaticText", value(node, "AXValue") == "Control computer" { placeholder = true }
            if role == "AXStaticText", label != "Usage",
               let text: String = value(node, "AXValue"), !text.isEmpty, text != "Control computer" {
                notices.append(String(text.prefix(500)))
            }
        }
        let field = fields.count == 1 ? fields.first : nil
        let names = buttons.map(\.name)
        if field != nil { mode = "text" }
        if names.contains(where: { $0.localizedCaseInsensitiveContains("voice input") ||
            $0.localizedCaseInsensitiveContains("stop listening") || $0 == "Stop Voice" }) {
            mode = "voice"
        }
        // On build 1002518 the stop button also exists when idle, under the mic.
        // During work it moves after the mic in the AX tree. "Working" can blink.
        let stopIndex = names.firstIndex(of: "Stop Skydive")
        let speakIndex = names.firstIndex(of: "Speak to Skydive")
        var activity = "unknown"
        if let stopIndex, let speakIndex, mode == "text" {
            activity = speakIndex < stopIndex ? "working" : "idle"
        }
        if working { activity = "working" }
        // During a usage pause the mic/stop order looks idle, even though
        // the same task is still live. Never press Continue automatically.
        if usagePause || names.contains("Continue") { activity = "usage_paused" }
        stop = stopIndex.map { buttons[$0].node }
        editor = field
        placeholderVisible = placeholder
        draft = metadataOnly ? nil : field.flatMap { value($0, "AXValue") }
        let hasDraft = metadataOnly ? (field.flatMap { value($0, "AXNumberOfCharacters") as Int? } ?? 0) > 0 : draft?.isEmpty == false
        state = State(installed: bundle != nil, version: bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            running: proc != nil, accessibility: ax, screenRecording: screen, locked: locked,
            composer: mode, activity: activity, hasDraft: hasDraft,
            focused: field.flatMap { value($0, "AXFocused") } ?? false, notices: notices)
    }

    func menuItem(_ title: String) -> AXUIElement? {
        session.first { value($0, "AXTitle") == title }
    }

    func preflight() throws {
        guard state.installed else {
            throw BridgeError("not_installed", "Install ChatGPT for Mac and complete Skydive setup.")
        }
        guard state.accessibility else {
            throw BridgeError("accessibility_required", "Allow \(permissionOwner) in macOS Accessibility, then reconnect the MCP client.")
        }
        guard !state.locked else { throw BridgeError("locked", "Unlock the Mac to use Skydive.") }
        guard state.composer != "voice" else {
            throw BridgeError("voice_active", "Switch Skydive to text mode first. The bridge leaves voice sessions alone.")
        }
        guard state.activity != "usage_paused" else {
            throw BridgeError("usage_paused", "Skydive is waiting for a usage decision on this Mac. Leave the current task intact.")
        }
        guard !state.hasDraft else {
            throw BridgeError("draft_present", "The Skydive composer already contains a draft. It was left intact.")
        }
    }

    static func awaitEditor(timeout: Double) throws -> Composer {
        let end = ProcessInfo.processInfo.systemUptime + timeout
        var current = Composer()
        while current.editor == nil && ProcessInfo.processInfo.systemUptime < end {
            if current.state.composer == "voice" { break }
            try pause(0.10)
            current = Composer()
        }
        try current.preflight()
        guard current.editor != nil else {
            throw BridgeError("no_composer", "Open the Skydive text composer from ChatGPT. Finish any setup or permission prompts.")
        }
        return current
    }

    private static func launchText(_ path: URL) throws {
        guard Bundle(url: path)?.bundleIdentifier == appID,
              UserDefaults(suiteName: appID)?.string(forKey: "skydive.launcherInput") == "text" else {
            throw BridgeError("text_mode_required", "First open Skydive in ChatGPT and send a typed request to select text mode.")
        }
        let launch = Process()
        launch.executableURL = URL(filePath: "/usr/bin/open")
        launch.arguments = [path.path]
        launch.standardInput = FileHandle.nullDevice
        launch.standardOutput = FileHandle.nullDevice
        launch.standardError = FileHandle.nullDevice
        try launch.run()
        launch.waitUntilExit()
        try pause(0.75)
    }

    static func open() throws -> Composer {
        var current = Composer()
        try current.preflight()
        if current.editor != nil { return current }
        if current.process == nil {
            // Reopening the application directly can start the microphone in voice mode.
            guard let path = locations.first(where: { Bundle(url: $0)?.bundleIdentifier == appID }) else {
                throw BridgeError("text_mode_required", "First open Skydive in ChatGPT and send a typed request to select text mode.")
            }
            try launchText(path)
            current = Composer()
            if current.state.composer == "unrecognized", let path = current.process?.bundleURL,
               current.menuItem("Hide Composer") != nil {
                try current.preflight()
                try launchText(path)
                current = Composer()
            }
        }
        if current.state.composer == "hidden", let show = current.menuItem("Show Composer") {
            try press(show)
        }
        return try awaitEditor(timeout: 5)
    }

    func ready(steer: Bool) throws {
        try preflight()
        guard state.composer == "text", draft == "", state.activity != "unknown" else {
            throw BridgeError("unknown_state", "Could not verify an empty Skydive text composer and its controls.")
        }
        guard steer || state.activity != "working" else {
            throw BridgeError("busy", "Skydive is working. Wait, or use jumpmaster_steer to give it a follow-up.")
        }
    }

    // AXFocused can lag behind the app's first responder. A different window
    // or control always wins over a stale positive flag on the text area.
    private func targetsEditor() -> Bool {
        guard let process, !process.isTerminated, let editor,
              let panel: AXUIElement = value(editor, "AXWindow"),
              value(panel, "AXTitle") == "Skydive Launcher" else { return false }
        let app = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 1.5)
        let window: AXUIElement? = value(app, "AXFocusedWindow")
        let field: AXUIElement? = value(app, "AXFocusedUIElement")
        return InputCheck.focused(flag: state.focused,
                                  matchingWindow: window.map { CFEqual($0, panel) },
                                  matchingField: field.map { CFEqual($0, editor) })
    }

    private func sameEditor(as other: Composer) -> Bool {
        guard let process, !process.isTerminated, let editor, let field = other.editor else { return false }
        return process.processIdentifier == other.process?.processIdentifier && CFEqual(editor, field)
    }

    private func refresh(steer: Bool) throws -> Composer {
        let current = Composer()
        try current.ready(steer: steer)
        guard sameEditor(as: current), current.state.activity == state.activity else { throw InputCheck.changed }
        return current
    }

    // Only retry while the field is positively empty. After a key is posted
    // the only permitted follow-up key here is Delete for our observed space.
    private func probe() throws -> Composer {
        guard let process else { throw InputCheck.changed }
        return try InputCheck.probe(
            sendSpace: { try send(.space, to: process) },
            observe: {
                let snapshot = Composer()
                let valid = sameEditor(as: snapshot) && snapshot.state.activity == state.activity
                    && snapshot.state.composer == "text" && !snapshot.state.locked && snapshot.targetsEditor()
                return (snapshot, valid ? snapshot.draft : nil, snapshot.placeholderVisible)
            },
            deleteSpace: { try send(.delete, to: process) },
            wait: { Thread.sleep(forTimeInterval: 0.06) }
        )
    }

    // The editor can appear before Show Composer changes to Hide Composer.
    // Following a keystroke, the combined stop-and-hide can persist for
    // another five seconds despite an empty, idle editor. Observe only.
    func settledEditor() throws -> Composer {
        var current = self
        let deadline = ProcessInfo.processInfo.systemUptime + 5.5
        while true {
            try current.ready(steer: false)
            if (try? current.idleControls()) != nil { return current }
            let transitioning = current.menuItem("Show Composer") != nil ||
                current.menuItem("Stop Skydive and Hide Composer") != nil
            guard transitioning, ProcessInfo.processInfo.systemUptime < deadline else {
                throw BridgeError("controls_unavailable", "Skydive has not restored its idle text controls. No action taken.")
            }
            try pause(0.15)
            current = try current.refresh(steer: false)
        }
    }

    // Two nonactivating panels can show a caret while neither owns keyboard
    // focus. Briefly make an empty Jumpmaster panel key, then relinquish it
    // synchronously. No event loop, input field, mouse event or app activation.
    @MainActor private func handBackFocus() throws {
        guard let process, let editor, placeholderVisible,
              let window: AXUIElement = value(editor, "AXWindow"),
              value(window, "AXTitle") == "Skydive Launcher" else { throw InputCheck.changed }
        let root = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1.5)
        let focusedWindow: AXUIElement? = value(root, "AXFocusedWindow")
        let focusedField: AXUIElement? = value(root, "AXFocusedUIElement")
        guard focusedWindow.map({ CFEqual($0, window) }) != false,
              focusedField.map({ CFEqual($0, editor) }) != false,
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 0.25,
              !CGEventSource.buttonState(.combinedSessionState, button: .left),
              !CGEventSource.buttonState(.combinedSessionState, button: .right) else { throw InputCheck.changed }
        let app = NSApplication.shared
        if !app.isRunning { app.setActivationPolicy(.accessory) }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 270, height: 42),
                            styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
        panel.title = "Jumpmaster • Restoring keyboard focus"
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.center()
        defer { panel.close() }
        _ = try refresh(steer: false).idleControls()
        try Task.checkCancellation()
        panel.makeKeyAndOrderFront(nil)
        panel.resignKey()
        panel.orderOut(nil)
    }

    @MainActor func prepareInput(steer: Bool) throws -> Composer {
        try ready(steer: steer)
        guard process != nil, let field = editor, CGPreflightPostEventAccess() else {
            throw BridgeError("input_permission", "Allow \(permissionOwner) in macOS Accessibility first.")
        }
        var current = self
        for attempt in 0..<2 {
            try Task.checkCancellation()
            if attempt == 1 {
                // Never take keyboard focus away from an active task.
                guard !steer else { break }
                current = try current.settledEditor()
                if !current.targetsEditor() {
                    try current.handBackFocus()
                    current = try current.refresh(steer: false)
                }
            }
            if !current.targetsEditor() {
                if let panel: AXUIElement = value(field, "AXWindow"), value(panel, "AXTitle") == "Skydive Launcher" {
                    _ = AXUIElementPerformAction(panel, "AXRaise" as CFString)
                }
                _ = AXUIElementSetAttributeValue(field, "AXFocused" as CFString, kCFBooleanTrue)
            }
            for poll in 0..<8 {
                if poll > 0 { try pause(0.08) }
                current = try current.refresh(steer: steer)
                if current.targetsEditor(), current.placeholderVisible {
                    try Task.checkCancellation()
                    let verified = try current.probe()
                    try Task.checkCancellation()
                    let cleared = try verified.refresh(steer: steer)
                    guard cleared.placeholderVisible, cleared.targetsEditor() else { throw InputCheck.changed }
                    return cleared
                }
                if poll == 2, !current.targetsEditor() {
                    _ = AXUIElementPerformAction(field, "AXPress" as CFString)
                    // The key-window change can land after the first AX request.
                    _ = AXUIElementSetAttributeValue(field, "AXFocused" as CFString, kCFBooleanTrue)
                }
            }
        }
        let advice = steer ? "Check the active task before steering again."
            : "If manual typing works, offer to prepare a draft using jumpmaster_open for the person to review and send."
        throw BridgeError("focus", "Skydive did not give the editor keyboard focus. No instruction was entered. \(advice) Do not loop or restart automatically.")
    }

    // Drafting is an explicit handoff. AXSelectedText edits the text view
    // directly even when it cannot receive process-targeted keyboard events.
    // It never posts a key, marks a submission or takes ownership of a task.
    func prepareDraft(_ text: String) throws -> Composer {
        let settled = try settledEditor()
        try pause(0.15)
        let current = try settled.refresh(steer: false)
        _ = try current.idleControls()
        guard current.placeholderVisible, let field = current.editor,
              let panel: AXUIElement = value(field, "AXWindow"),
              value(panel, "AXTitle") == "Skydive Launcher",
              value(field, "AXValue") == "" else { throw InputCheck.changed }
        try Task.checkCancellation()
        guard AXUIElementSetAttributeValue(field, "AXSelectedText" as CFString, text as CFString) == .success else {
            throw BridgeError("write_failed", "Skydive rejected draft entry. No key was sent. Inspect the field.")
        }
        try pause(0.25)
        let filled = Composer()
        guard current.sameEditor(as: filled), filled.state.composer == "text", !filled.state.locked,
              filled.state.activity == "idle", !filled.placeholderVisible, filled.draft == text else {
            throw BridgeError("draft_changed", "Could not verify the unsent draft. Inspect the field. No key was sent.")
        }
        return filled
    }

    @MainActor static func submit(_ instruction: String, steer: Bool, session: SessionLock) throws -> State {
        let current = try open().prepareInput(steer: steer)
        guard let editor = current.editor, let proc = current.process,
              value(editor, "AXValue") == "" else { throw InputCheck.changed }
        try Task.checkCancellation()
        guard AXUIElementSetAttributeValue(editor, "AXValue" as CFString, instruction as CFString) == .success else {
            throw BridgeError("write_failed", "Skydive rejected text input. No Return key was sent.")
        }
        try pause(0.24)
        let filled = Composer()
        guard filled.draft == instruction, !filled.placeholderVisible, filled.state.composer == "text",
              !filled.state.locked, current.sameEditor(as: filled), filled.targetsEditor(),
              filled.state.activity == current.state.activity else {
            throw BridgeError("draft_changed", "The field or activity changed before submission. No Return key was sent. Inspect the composer.")
        }
        try Task.checkCancellation()
        try session.submitting()
        try send(.enter, to: proc)
        for _ in 0..<28 {
            try pause(0.10)
            let after = Composer()
            if after.process?.processIdentifier == proc.processIdentifier, after.draft == "",
               after.state.composer == "text", after.state.activity == "working" {
                return after.state
            }
        }
        // Never retry Return, clear a changed draft or imply that the task succeeded.
        throw BridgeError("unconfirmed", "Skydive did not confirm submission. Check its composer and jumpmaster_read before retrying. A draft may remain.")
    }

    func idleControls() throws -> AXUIElement {
        try ready(steer: false)
        guard let stopItem = menuItem("Stop Skydive"), value(stopItem, "AXEnabled") == false,
              let hide = menuItem("Hide Composer"), value(hide, "AXEnabled") == true else {
            throw BridgeError("controls_unavailable", "Skydive did not offer idle text controls. No action taken.")
        }
        return hide
    }

    // Only the plain Hide command is safe here. During a task Skydive can
    // replace it with a combined stop-and-hide command.
    func hide() throws -> State {
        guard let process else { return state }
        try preflight()
        if state.composer == "hidden", menuItem("Show Composer") != nil { return state }
        try ready(steer: false)
        try pause(0.15)
        let current = Composer()
        guard current.process?.processIdentifier == process.processIdentifier else {
            throw BridgeError("unknown_state", "Skydive changed while preparing to hide.")
        }
        try press(current.idleControls())
        for _ in 0..<24 {
            try pause(0.1)
            let after = Composer()
            if after.process == nil { return after.state }
            if after.process?.processIdentifier == process.processIdentifier,
               after.state.composer == "hidden", after.menuItem("Show Composer") != nil { return after.state }
        }
        throw BridgeError("hide_unconfirmed", "Hide Composer was pressed once. Check the Skydive panel before retrying.")
    }

    func cancel() throws -> State {
        if !state.accessibility || state.activity == "usage_paused" { try preflight() }
        guard state.composer != "voice" else {
            throw BridgeError("voice_active", "Use Skydive's waveform to end a voice session.")
        }
        if state.activity == "idle" || state.composer == "hidden" || process == nil { return state }
        guard state.activity == "working" else {
            throw BridgeError("unknown_state", "Cannot identify the active Skydive stop control. Use Esc twice on the Mac.")
        }
        try press(stop)
        for _ in 0..<20 {
            try pause(0.1)
            let after = Composer().state
            if after.activity == "idle" || after.composer == "hidden" { return after }
        }
        throw BridgeError("stop_unconfirmed", "Stop was pressed. Verify Skydive or press Esc twice on the Mac.")
    }
}

func pause(_ seconds: Double) throws {
    try Task.checkCancellation()
    Thread.sleep(forTimeInterval: seconds)
}
