import Cocoa

struct Request: Decodable {
    let action: String
    let instruction: String?
    let images: Bool?
    var message_id: String? = nil
    var verify_input: Bool? = nil
    var draft: String? = nil
}

struct Result: Encodable {
    var state: State?
    var reservation: Reservation?
    var outcome: String?
    var submitted: Bool?
    var message_id: String?
    var overlays: [Overlay]?
    var error: BridgeError?
}

#if !JUMPMASTER_NATIVE
@main
#endif
struct Bridge {
    static func sharedStatus() throws -> Result {
        var state = Composer(metadataOnly: true).state
        var snapshot = try SessionLock.inspect()
        // AX can briefly lose the nonactivating panel during transitions.
        // Retry the observation only. Keep unknown if evidence is missing.
        for _ in 0..<2 {
            guard snapshot.marked, state.running, state.accessibility, !state.locked,
                  state.activity == "unknown", state.composer != "voice" else { break }
            try pause(0.09)
            state = Composer(metadataOnly: true).state
            snapshot = try SessionLock.inspect()
        }
        return Result(state: state, reservation: Reservation(snapshot, activity: state.activity))
    }

    @MainActor static func handle(_ input: Request, session: SessionLock) async throws -> Result {
        switch input.action {
        case "status":
            return Result(state: Composer().state)
        case "read":
            let current = Composer()
            guard current.state.screenRecording else {
                throw BridgeError("screen_recording_required", "Allow \(permissionOwner) in Screen & System Audio Recording to read Skydive replies.")
            }
            guard !current.state.locked else { throw BridgeError("locked", "Unlock the Mac first.") }
            guard let pid = current.process?.processIdentifier else { return Result(overlays: []) }
            return Result(overlays: try await readOverlays(pid: pid, images: input.images ?? false))
        case "open":
            if let text = input.draft {
                guard input.verify_input != true, text.utf16.count <= 8000,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.contains("\0") else {
                    throw BridgeError("invalid_arguments", "Provide one nonblank draft of up to 8000 characters without verify_input.")
                }
                let filled = try Composer.open().prepareDraft(text)
                return Result(state: filled.state, outcome: "draft_ready", submitted: false)
            }
            let current = try Composer.open()
            if input.verify_input == true {
                let idle = try current.settledEditor()
                return Result(state: try idle.prepareInput(steer: false).state, outcome: "input_verified")
            }
            return Result(state: current.state)
        case "dismiss":
            guard let id = input.message_id, id.utf8.count == 24, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw BridgeError("invalid_arguments", "Use one message_id from jumpmaster_read.")
            }
            return try await Dismiss.one(id)
        case "hide":
            let current = Composer()
            return Result(state: try current.hide(),
                          outcome: current.state.composer == "text" ? "hidden" : "already_hidden")
        case "run", "steer":
            guard let text = input.instruction, text.utf16.count <= 8000,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.contains("\0") else {
                throw BridgeError("invalid_instruction", "Provide 1–8000 characters of nonblank text.")
            }
            return Result(state: try Composer.submit(text, steer: input.action == "steer", session: session))
        case "stop":
            return Result(state: try Composer().cancel())
        default:
            throw BridgeError("unsupported", "Unknown Skydive command.")
        }
    }

    private static func write(_ result: Result) {
        if var data = try? JSONEncoder().encode(result) {
            data.append(10)
            FileHandle.standardOutput.write(data)
        }
    }

    @MainActor private static func respond(_ data: Data, _ session: SessionLock) async {
        do {
            let input = try JSONDecoder().decode(Request.self, from: data)
            write(try await handle(input, session: session))
        } catch let error as BridgeError { write(Result(error: error)) }
        catch { write(Result(error: BridgeError("native_error", error.localizedDescription))) }
    }

    @MainActor static func main() async {
        _ = NSScreen.screens
        do {
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--reset",
               let action = ResetAction(rawValue: CommandLine.arguments[2]) {
                let request = Task { try await Recovery.request(action) }
                FileHandle.standardInput.readabilityHandler = { input in
                    if input.availableData.isEmpty { request.cancel(); input.readabilityHandler = nil }
                }
                write(try await request.value)
                return
            }
            if CommandLine.arguments.dropFirst().first == "--status" {
                write(try sharedStatus())
                return
            }
            let session = try SessionLock()
            defer { withExtendedLifetime(session) {} }
            if CommandLine.arguments.dropFirst().first == "--session" {
                // The Node server keeps this same helper alive until the
                // final reply. An unexpected EOF leaves the recovery marker.
                write(Result(outcome: "acquired"))
                while let line = readLine() {
                    if line == "finish" { session.finish(); return }
                    await respond(Data(line.utf8), session)
                }
            } else {
                await respond(FileHandle.standardInput.readDataToEndOfFile(), session)
            }
        } catch let error as BridgeError { write(Result(error: error)) }
        catch { write(Result(error: BridgeError("lock", "Cannot reserve Skydive."))) }
    }
}
