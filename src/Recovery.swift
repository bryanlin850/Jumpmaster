import Cocoa
import LocalAuthentication

enum ResetAction: String {
    case stop = "stop_orphan"
    case restart = "restart_idle"

    var button: String { self == .stop ? "Stop Task" : "Restart Skydive" }
    var reason: String {
        self == .stop
            ? "The Jumpmaster connection appears to have ended. Stop the task currently running in Skydive? Actions already taken will remain in effect."
            : "Quit and reopen the idle Skydive app. Visible drawings and replies may disappear."
    }

    func validate(lock: SessionLock.Snapshot, activity: String) throws {
        guard !lock.held else { throw SessionLock.busy }
        switch self {
        case .stop:
            guard lock.marked && activity == "working" else {
                throw BridgeError("no_orphan", "No running task with a disconnected Jumpmaster owner was detected.")
            }
        case .restart:
            guard activity == "idle" else {
                throw BridgeError("not_idle", "Restart requires a visible idle Skydive text composer.")
            }
        }
    }
}

private enum Approval {
    static let denied = BridgeError("approval_required", "Mac approval was cancelled, expired or unavailable. No reset was performed.")

    // A model can request the prompt. It cannot supply the answer or the
    // device-owner authentication, and neither decision is reused.
    static func confirm(_ action: ResetAction) async throws {
        let settings = [
            kCFUserNotificationAlertHeaderKey as String: "Jumpmaster — " + action.button + "?",
            kCFUserNotificationAlertMessageKey as String: action.reason + " Approve only if you requested this. macOS will ask you to authenticate.",
            kCFUserNotificationDefaultButtonTitleKey as String: "Cancel",
            kCFUserNotificationAlternateButtonTitleKey as String: action.button
        ]
        var error: Int32 = 0
        guard let alert = CFUserNotificationCreate(nil, 22, CFOptionFlags(kCFUserNotificationCautionAlertLevel),
                                                   &error, settings as CFDictionary), error == 0 else { throw denied }
        let selected = await withTaskCancellationHandler {
            await Task.detached {
                var flags: CFOptionFlags = 0
                let result = CFUserNotificationReceiveResponse(alert, 22, &flags)
                return result == 0 && (flags & 3) == CFOptionFlags(kCFUserNotificationAlternateResponse)
            }.value
        } onCancel: { CFUserNotificationCancel(alert) }
        try Task.checkCancellation()
        guard selected else { throw denied }
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        context.touchIDAuthenticationAllowableReuseDuration = 0
        let timeout = Task {
            try await Task.sleep(for: .seconds(23))
            context.invalidate()
        }
        defer { timeout.cancel(); context.invalidate() }
        let approved = await withTaskCancellationHandler {
            (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: "Jumpmaster: " + action.reason)) == true
        } onCancel: { context.invalidate() }
        try Task.checkCancellation()
        guard approved else { throw denied }
    }
}

@MainActor enum Recovery {
    private static let changed = BridgeError("target_changed", "The reservation or Skydive state changed. No reset was performed.")

    private static func check(_ action: ResetAction, _ lock: SessionLock.Snapshot) throws -> Composer {
        guard !lock.held else { throw SessionLock.busy }
        let c = Composer()
        try c.preflight()
        try action.validate(lock: lock, activity: c.state.activity)
        try c.ready(steer: action == .stop)
        guard let process = c.process, !process.isTerminated else { throw changed }
        if action == .stop {
            guard let launch = process.launchDate, launch.timeIntervalSince1970 <= lock.timestamp,
                  c.stop != nil else { throw changed }
        } else {
            _ = try c.idleControls()
            guard UserDefaults(suiteName: appID)?.string(forKey: "skydive.launcherInput") == "text",
                  let url = process.bundleURL, locations.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) else { throw changed }
        }
        return c
    }

    static func request(_ action: ResetAction) async throws -> Result {
        // Do not hold the composer lock while the human considers the prompt.
        // Serializing approval windows also prevents duplicate prompts.
        guard try !SessionLock.inspect().held else { throw SessionLock.busy }
        let prompt = try SessionLock.promptLock()
        defer { close(prompt) }
        let snapshot = try SessionLock.inspect()
        let initial = try check(action, snapshot)
        guard let process = initial.process, let editor = initial.editor else { throw changed }
        try await Approval.confirm(action)
        try Task.checkCancellation()
        let guardLock = try SessionLock(recovering: snapshot)
        defer { withExtendedLifetime(guardLock) {} }
        let current = try check(action, snapshot)
        guard !process.isTerminated, current.process?.processIdentifier == process.processIdentifier,
              let currentEditor = current.editor, CFEqual(editor, currentEditor) else { throw changed }
        try Task.checkCancellation()
        switch action {
        case .stop:
            guard let old = initial.stop, let button = current.stop, CFEqual(old, button) else { throw changed }
            _ = try current.cancel()
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(250))
                let c = Composer()
                guard c.state.activity == "idle", c.process?.processIdentifier == process.processIdentifier else {
                    throw BridgeError("stop_unconfirmed", "Stop was requested. Check shared status before taking further action.")
                }
            }
            guardLock.finish()
            return Result(outcome: "orphan_stopped")
        case .restart:
            guard process.terminate() else {
                throw BridgeError("quit_failed", "Skydive declined to quit normally. No force quit was attempted.")
            }
            for _ in 0..<50 where !process.isTerminated { try await Task.sleep(for: .milliseconds(100)) }
            guard process.isTerminated else {
                throw BridgeError("quit_unconfirmed", "Skydive did not finish quitting. No force quit or second launch was attempted.")
            }
            let reopened = try Composer.open()
            try reopened.ready(steer: false)
            guardLock.finish()
            return Result(outcome: "restarted")
        }
    }
}
