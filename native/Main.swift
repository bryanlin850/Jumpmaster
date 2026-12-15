import Cocoa

@main enum Main {
    static func config() -> String {
        let executable = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
        let server: Object = ["command": executable, "args": ["--connect"]]
        let config: Object = ["mcpServers": ["jumpmaster": server]]
        let json = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: json ?? Data(), as: UTF8.self)
    }

    @MainActor static func main() {
        let mode = CommandLine.arguments.dropFirst().first
        switch mode {
        case "--config":
            print(config())
        case "--connect", "--stdio", "--doctor":
            do { try Connection.run(checkOnly: mode == "--doctor") }
            catch {
                FileHandle.standardError.write(Data("Jumpmaster could not start. Check the installed app bundle.\n".utf8))
                exit(1)
            }
        case "--worker", "--check":
            signal(SIGPIPE, SIG_IGN)
            let app = NSApplication.shared
            let delegate = Worker(checkOnly: mode == "--check")
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        default:
            NSApplication.shared.setActivationPolicy(.regular)
            SetupApp.main()
        }
    }
}

// Finder can send a reopen event to a background MCP session if the user
// closed the setup window. Handle it without interrupting the connection.
@MainActor private final class Worker: NSObject, NSApplicationDelegate {
    private let checkOnly: Bool
    init(checkOnly: Bool) { self.checkOnly = checkOnly }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                let server = try Server()
                let out = FileHandle.standardOutput
                try out.write(contentsOf: Data([10]))
                if checkOnly {
                    let status: Object
                    do {
                        let session = try SessionLock()
                        status = try withExtendedLifetime(session) { try Pilot().status() }
                    } catch let error as BridgeError { status = ["error": try asObject(error)] }
                    var report = try JSONSerialization.data(withJSONObject: status, options: .prettyPrinted)
                    report.append(10)
                    try out.write(contentsOf: report)
                } else {
                    await server.serve()
                }
                exit(0)
            } catch { exit(1) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let id = Bundle.main.bundleIdentifier,
           let setup = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: {
               $0.activationPolicy == .regular && !$0.isTerminated
           }) {
            setup.activate()
        } else {
            let launch = NSWorkspace.OpenConfiguration()
            launch.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: launch)
        }
        return false
    }
}
