import Cocoa

struct Request: Decodable {
    let action: String
    let instruction: String?
    let images: Bool?
    var message_id: String? = nil
}

struct Result: Encodable {
    var state: State?
    var outcome: String?
    var message_id: String?
    var overlays: [Overlay]?
    var error: BridgeError?
}

#if !JUMPMASTER_NATIVE
@main
#endif
struct Bridge {
    private static func acquire() throws -> Int32 {
        // Keep the shared lock path compatible with previously installed connectors. Hold it only for
        // direct UI changes, so stop/steer remain available while a task runs.
        let folder = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appending(path: "skydive-mcp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let file = open(folder.appending(path: "composer.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw BridgeError("lock", "Cannot open the local composer lock.") }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            close(file)
            throw BridgeError("busy", "Another local MCP client is changing the composer. Check status shortly.")
        }
        return file
    }

    static func exclusive<T>(_ operation: () throws -> T) throws -> T {
        let file = try acquire()
        defer { close(file) }
        return try operation()
    }

    @MainActor static func handle(_ input: Request) async throws -> Result {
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
            return Result(state: try exclusive { try Composer.open().state })
        case "dismiss":
            guard let id = input.message_id, id.utf8.count == 24, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw BridgeError("invalid_arguments", "Use one message_id from jumpmaster_read.")
            }
            let file = try acquire()
            defer { close(file) }
            return try await Dismiss.one(id)
        case "hide":
            return try exclusive {
                let current = Composer()
                return Result(state: try current.hide(),
                              outcome: current.state.composer == "text" ? "hidden" : "already_hidden")
            }
        case "run", "steer":
            guard let text = input.instruction, text.utf16.count <= 8000,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !text.contains("\0") else {
                throw BridgeError("invalid_instruction", "Provide 1–8000 characters of nonblank text.")
            }
            return Result(state: try exclusive { try Composer.submit(text, steer: input.action == "steer") })
        case "stop":
            return Result(state: try exclusive { try Composer().cancel() })
        default:
            throw BridgeError("unsupported", "Unknown Skydive command.")
        }
    }

    @MainActor static func main() async {
        _ = NSScreen.screens
        let result: Result
        do {
            let input = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
            result = try await handle(input)
        } catch let error as BridgeError {
            result = Result(error: error)
        } catch {
            result = Result(error: BridgeError("native_error", error.localizedDescription))
        }
        if let encoded = try? JSONEncoder().encode(result) { FileHandle.standardOutput.write(encoded) }
    }
}
