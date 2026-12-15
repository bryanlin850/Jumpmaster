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

func walk(_ element: AXUIElement, depth: Int = 10) -> [AXUIElement] {
    if depth == 0 { return [element] }
    return [element] + children(element).flatMap { walk($0, depth: depth - 1) }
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
            if let panel = windows?.first(where: { value($0, "AXTitle") == "Skydive Launcher" }) {
                nodes = walk(panel)
                mode = "unrecognized"
            }
            if let bar: AXUIElement = value(root, "AXMenuBar"),
               let item = children(bar).first(where: { value($0, "AXTitle") == "Session" }) {
                menu = walk(item, depth: 2)
            }
        } else if !ax { mode = "permission_required" }
        session = menu
        var field: AXUIElement?
        var buttons: [(name: String, node: AXUIElement)] = []
        var working = false
        var usagePause = false
        var placeholder = false
        var notices: [String] = []
        for node in nodes {
            let role: String = value(node, "AXRole") ?? ""
            let label: String = value(node, "AXDescription") ?? ""
            if role == "AXTextArea", label == "Instructions" { field = node }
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

    static func submit(_ instruction: String, steer: Bool, session: SessionLock) throws -> State {
        var current = try open()
        try current.ready(steer: steer)
        guard CGPreflightPostEventAccess() else {
            throw BridgeError("input_permission", "Allow \(permissionOwner) in macOS Accessibility first.")
        }
        // A resting nonactivating launcher may ignore AXFocused. Ask macOS
        // to reopen the same idle text panel before testing keyboard input.
        if !current.state.focused, current.state.activity == "idle",
           let path = current.process?.bundleURL,
           UserDefaults(suiteName: appID)?.string(forKey: "skydive.launcherInput") == "text" {
            try launchText(path)
            current = try awaitEditor(timeout: 1)
        }
        for attempt in 0..<3 {
            if current.state.focused { break }
            try current.ready(steer: steer)
            if let field = current.editor {
                _ = AXUIElementSetAttributeValue(field, "AXFocused" as CFString, kCFBooleanTrue)
            }
            try pause(0.22)
            current = try awaitEditor(timeout: 1)
            // A non-key resting panel sometimes ignores focus requests. Reopen
            // via the text menu only if it explicitly offers a plain Hide.
            if attempt == 1, !current.state.focused, current.state.activity == "idle",
               let hide = current.menuItem("Hide Composer") {
                try current.ready(steer: steer)
                try press(hide)
                try pause(1.1)
                current = try open()
            }
        }
        try current.ready(steer: steer)
        guard current.state.focused else {
            throw BridgeError("focus", "Skydive did not focus its text field. Select the Skydive text box and try again. Nothing was entered.")
        }
        guard let editor = current.editor, let proc = current.process else {
            throw BridgeError("no_editor", "The Skydive text field disappeared.")
        }
        // After focus changes, AXValue can update a detached editor while the
        // visible panel still shows its placeholder. Verify real editing first.
        try send(.space, to: proc)
        try pause(0.16)
        let primed = Composer()
        guard primed.draft == " ", primed.state.focused, !primed.placeholderVisible,
              let primedEditor = primed.editor, CFEqual(primedEditor, editor) else {
            throw BridgeError("focus", "The Skydive field did not accept a test space. No instruction was sent. Check the composer.")
        }
        try send(.delete, to: proc)
        try pause(0.13)
        current = Composer()
        try current.ready(steer: steer)
        guard current.state.focused, let input = current.editor, CFEqual(input, editor) else {
            throw BridgeError("focus", "Skydive lost focus. No instruction was sent.")
        }
        guard AXUIElementSetAttributeValue(editor, "AXValue" as CFString, instruction as CFString) == .success else {
            throw BridgeError("write_failed", "Skydive rejected text input. No Return key was sent.")
        }
        try pause(0.24)
        let filled = Composer()
        guard filled.draft == instruction, !filled.placeholderVisible, filled.state.composer == "text",
              !filled.state.locked, filled.state.focused,
              let check = filled.editor, CFEqual(check, editor), steer || filled.state.activity == "idle" else {
            throw BridgeError("draft_changed", "The field or activity changed before submission. No Return key was sent. Inspect the composer.")
        }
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
