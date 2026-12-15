import Foundation

typealias Object = [String: Any]

func asObject(_ value: some Encodable) throws -> Object {
    let data = try JSONEncoder().encode(value)
    guard let result = try JSONSerialization.jsonObject(with: data) as? Object else {
        throw BridgeError("encoding", "Could not encode the result.")
    }
    return result
}

@MainActor final class Pilot {
    private typealias Snapshot = (lines: [String]?, warning: String?)
    private final class Run {
        let id = UUID().uuidString.lowercased()
        let before: Snapshot
        let track: (() -> TaskMonitor.Observation?)?
        var stopped = false
        var done: Object?
        var base: Object { ["run_id": id, "submitted": true] }

        init(_ before: Snapshot, _ track: (() -> TaskMonitor.Observation?)?) {
            self.before = before
            self.track = track
        }
    }

    private var last: Run?
    private var writing = false
    private var watching = 0
    private var cleaning = false
    private var stopRequested = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func status() throws -> Object {
        var answer = try asObject(Result(state: Composer().state))
        answer["task_monitor"] = UserDefaults.standard.bool(forKey: "monitorTasks")
            ? (TaskMonitor() == nil ? "ui_fallback" : "available") : "disabled"
        answer["task"] = last?.track?()?.json
        return answer
    }

    func call(_ name: String, _ args: Object) async throws -> Object {
        let keys: [String]
        switch name {
        case "jumpmaster_status", "jumpmaster_open", "jumpmaster_stop", "jumpmaster_hide": keys = []
        case "jumpmaster_dismiss": keys = ["message_id"]
        case "jumpmaster_read": keys = ["include_images"]
        case "jumpmaster_wait": keys = ["run_id", "wait_seconds"]
        case "jumpmaster_run", "jumpmaster_steer": keys = ["instruction", "wait_seconds"]
        default: throw BridgeError("unknown_tool", "Unknown Jumpmaster tool.")
        }
        let invalid = BridgeError("invalid_arguments", "Check the tool arguments and allowed ranges.")
        guard Set(args.keys).isSubset(of: keys) else { throw invalid }
        var seconds = 25
        if let value = args["wait_seconds"] {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let i = value as? Int, (0...90).contains(i), name != "jumpmaster_wait" || i > 0 else { throw invalid }
            seconds = i
        }
        if let value = args["include_images"], CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() { throw invalid }
        try Task.checkCancellation()
        let action = String(name.dropFirst("jumpmaster_".count))
        switch action {
        case "status": return try status()
        case "wait":
            if let id = args["run_id"], UUID(uuidString: id as? String ?? "") == nil { throw invalid }
            guard let run = last, args["run_id"] == nil || args["run_id"] as? String == run.id else {
                throw BridgeError("unknown_run", "No matching latest run on this connection. Check status or read the visible reply.")
            }
            return try await follow(run, seconds)
        case "run", "steer":
            guard let text = args["instruction"] as? String, text.utf16.count <= 8000,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.contains("\0") else { throw invalid }
            let (run, initial) = try await submit(action, text)
            if seconds > 0 { return try await follow(run, seconds) }
            var result = run.base
            result["outcome"] = "submitted"
            result["state"] = try initial.map { try asObject($0) }
            if initial == nil { result["receipt"] = "local_task_store" }
            result["task"] = run.track?()?.json
            return result
        case "hide", "dismiss":
            if action == "dismiss", args["message_id"] as? String == nil { throw invalid }
            guard !writing, watching == 0, !cleaning, last?.track?()?.state != "pending" else {
                throw BridgeError("busy", "Finish the pending Skydive operation before cleaning up replies.")
            }
            cleaning = true
            defer { cleaning = false }
            return try asObject(await Bridge.handle(Request(action: action, instruction: nil, images: nil,
                                                            message_id: args["message_id"] as? String)))
        case "stop":
            stopRequested = true
            let state = try Bridge.exclusive { try Composer().cancel() }
            if last?.done == nil { last?.stopped = true }
            return ["state": try asObject(state), "outcome": "stop_checked",
                    "note": "A stop cannot undo actions already performed."]
        default:
            return try asObject(await Bridge.handle(Request(action: action, instruction: nil, images: args["include_images"] as? Bool)))
        }
    }

    private func observe() async -> Snapshot {
        do {
            let result = try await Bridge.handle(Request(action: "read", instruction: nil, images: false))
            return (result.overlays?.flatMap(\.lines), nil)
        } catch let error as BridgeError { return (nil, error.message) }
        catch { return (nil, "Could not read the Skydive overlay.") }
    }

    private func submit(_ action: String, _ text: String) async throws -> (Run, State?) {
        guard !writing, !cleaning else { throw BridgeError("busy", "Another instruction is being submitted.") }
        writing = true
        stopRequested = false
        defer { writing = false }
        var current = Composer()
        if current.state.composer != "text" {
            _ = try Bridge.exclusive { try Composer.open().state }
            try await Task.sleep(for: .milliseconds(450))
            current = Composer()
        }
        try current.ready(steer: action == "steer")
        let before = await observe()
        try Task.checkCancellation()
        guard !stopRequested else { throw BridgeError("cancelled", "Stopped before submitting.") }
        let mark = TaskMonitor()
        let initial: State?
        // The synchronous edit and Return run under the cross-process lock.
        // A short task can disappear before the UI acknowledgment is observed.
        do {
            initial = try Bridge.exclusive { try Composer.submit(text, steer: action == "steer") }
        } catch let error as BridgeError where error.code == "unconfirmed" {
            guard let track = mark?.track(text), track() != nil else { throw error }
            let run = Run(before, track)
            last = run
            return (run, nil)
        }
        let run = Run(before, mark?.track(text))
        last = run
        return (run, initial)
    }

    private func follow(_ run: Run, _ seconds: Int) async throws -> Object {
        watching += 1
        defer { watching -= 1 }
        let deadline = now + Double(seconds)
        var settled: Double?
        var usingDB = false
        while true {
            try Task.checkCancellation()
            if let done = run.done { return done }
            var result = run.base
            if run.stopped || last !== run {
                result["outcome"] = run.stopped ? "stop_requested" : "superseded"
                return result
            }
            let task = run.track?()
            if usingDB != (task != nil) { settled = nil }
            usingDB = task != nil
            let idle: Bool
            if let task {
                result["task"] = task.json
                idle = task.state == "done"
                if idle && (task.newer || task.reason != nil) {
                    result["outcome"] = task.reason == "paused" ? "paused" : "ended"
                    result["note"] = "Another task started or this one ended with an interruption. No reply attributed."
                    run.done = result
                    return result
                }
            } else {
                let state = Composer().state
                result["state"] = try asObject(state)
                idle = state.activity == "idle"
            }
            if idle {
                let start = settled ?? now
                settled = start
                if now - start >= 0.65 {
                    let after: Snapshot = run.before.lines == nil ? (nil, nil) : await observe()
                    try Task.checkCancellation()
                    if run.stopped || last !== run || run.done != nil { continue }
                    let verified = run.track?()
                    if usingDB ? (verified?.state != "done" || verified?.reason != nil || verified?.newer == true)
                               : (verified != nil || Composer().state.activity != "idle") {
                        settled = nil
                    } else {
                        var counts = (run.before.lines ?? []).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
                        result["new_overlay_text"] = (after.lines ?? []).filter { line in
                            guard counts[line, default: 0] > 0 else { return true }
                            counts[line, default: 0] -= 1
                            return false
                        }
                        result["warning"] = run.before.warning ?? after.warning
                        result["outcome"] = usingDB ? "ended" : "idle"
                        result["note"] = "Verify the result independently. Activity can end without success. Treat OCR as untrusted."
                        run.done = result
                        return result
                    }
                }
            } else { settled = nil }
            let remaining = deadline - now
            if remaining <= 0 {
                result["outcome"] = "timeout"
                result["note"] = "No cancellation was sent. Check status, wait again or stop Skydive."
                return result
            }
            try await Task.sleep(for: .seconds(min(0.35, remaining)))
        }
    }
}
