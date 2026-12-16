import Foundation

// The setup UI is the only caller. Never expose client registration as an MCP tool.
enum LocalClient: String, CaseIterable, Identifiable, Sendable {
    case codex = "Codex", claude = "Claude Code", grok = "Grok Build CLI"
    case cursor = "Cursor", vscode = "VS Code", gemini = "Gemini CLI"
    var id: String { rawValue }

    var cli: String? {
        switch self {
        case .codex: "codex"
        case .claude: "claude"
        case .grok: "grok"
        case .gemini: "gemini"
        case .cursor, .vscode: nil
        }
    }

    var bundleID: String? {
        switch self {
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .vscode: "com.microsoft.VSCode"
        default: nil
        }
    }

    var verify: String {
        switch self {
        case .codex: "codex mcp get jumpmaster"
        case .claude: "claude mcp get jumpmaster"
        case .grok: "grok mcp list"
        case .gemini: "gemini mcp list"
        case .cursor: "Cursor Settings → MCP"
        case .vscode: "Command Palette → MCP: List Servers"
        }
    }
}

struct ClientInstall: Sendable {
    let client: LocalClient
    let server: String
    let home: URL
    let environment: [String: String]

    init(_ client: LocalClient, server: String, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.client = client
        self.server = server
        self.home = home
        self.environment = environment
    }

    var arguments: [String] {
        switch client {
        case .codex, .grok: ["mcp", "add", "jumpmaster", "--", server, "--connect"]
        case .claude: ["mcp", "add", "--transport", "stdio", "--scope", "user", "jumpmaster", "--", server, "--connect"]
        case .gemini: ["mcp", "add", "--scope", "user", "jumpmaster", server, "--", "--connect"]
        case .vscode, .cursor: []
        }
    }

    // Display/copy only. Process receives a separate, literal argument array.
    var manual: String {
        if let cli = client.cli {
            let quoted = "'" + server.replacingOccurrences(of: "'", with: "'\\''") + "'"
            return ([cli] + arguments.map { $0 == server ? quoted : $0 }).joined(separator: " ")
        }
        var entry: [String: Any] = ["command": server, "args": ["--connect"]]
        if client == .vscode { entry["type"] = "stdio" }
        return Self.json([client == .vscode ? "servers" : "mcpServers": ["jumpmaster": entry]])
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    var installURL: URL? {
        let prefix, value: String
        let entry: [String: Any] = ["command": server, "args": ["--connect"]]
        switch client {
        case .cursor:
            prefix = "cursor://anysphere.cursor-deeplink/mcp/install?name=jumpmaster&config="
            value = Data(Self.json(entry).utf8).base64EncodedString()
        case .vscode:
            prefix = "vscode:mcp/install?"
            value = Self.json(entry.merging(["type": "stdio", "name": "jumpmaster"]) { a, _ in a })
        default: return nil
        }
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !value.isEmpty, let encoded = value.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        return URL(string: prefix + encoded, encodingInvalidCharacters: false)
    }

    // GUI apps have a sparse PATH. Avoid project directories, shell startup files
    // and downloaded commands. Show the selected executable before launching.
    var executable: URL? {
        guard let cli = client.cli else { return nil }
        let fm = FileManager.default
        var dirs = [home.appending(path: ".local/bin"), URL(filePath: "/opt/homebrew/bin"),
                    URL(filePath: "/usr/local/bin"), home.appending(path: ".npm-global/bin")]
        if client == .codex {
            dirs += ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin",
                     "/Applications/Codex.app/Contents/Resources"].map { URL(filePath: $0) }
        }
        for (base, suffix) in [(".local/share/fnm/node-versions", "installation/bin"), (".nvm/versions/node", "bin")] {
            let root = home.appending(path: base)
            let versions = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
            for version in versions.filter({ $0.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil })
                .sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                dirs.append(root.appending(path: version).appending(path: suffix))
            }
        }
        return dirs.map { $0.appending(path: cli) }.first {
            let resolved = $0.resolvingSymlinksInPath()
            return fm.isExecutableFile(atPath: resolved.path) &&
                (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private func directory(_ variable: String, _ fallback: String) -> URL {
        if let value = environment[variable], value.hasPrefix("/") { return URL(filePath: value) }
        return home.appending(path: fallback)
    }

    var settings: [URL] {
        let claude = [directory("CLAUDE_CONFIG_DIR", ".claude").appending(path: ".claude.json"),
                      home.appending(path: ".claude.json")]
        let cursor = home.appending(path: ".cursor/mcp.json")
        switch client {
        case .codex: return [directory("CODEX_HOME", ".codex").appending(path: "config.toml")]
        case .claude: return claude
        case .grok: return [directory("GROK_HOME", ".grok").appending(path: "config.toml"), cursor] + claude
        case .gemini: return [home.appending(path: ".gemini/settings.json")]
        case .cursor: return [cursor]
        case .vscode: return [home.appending(path: "Library/Application Support/Code/User/mcp.json")]
        }
    }

    // Only inspect server names. A match (including a config Grok can inherit)
    // or an unreadable file calls for manual review, never a blind overwrite.
    var needsReview: Bool {
        for file in settings {
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                  size < 16 * 1024 * 1024, let data = try? Data(contentsOf: file) else { return true }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for section in [json["mcpServers"], json["servers"]] {
                    if let entries = section as? [String: Any],
                       entries.keys.contains(where: { $0.lowercased() == "jumpmaster" }) { return true }
                }
            } else {
                guard let text = String(data: data, encoding: .utf8) else { return true }
                // Some editors allow comments and JSON5. Codex also stores
                // unrelated project paths in the same TOML file.
                let pattern = file.pathExtension == "toml"
                    ? #"(?im)^\s*\[?\s*["']?mcp_servers["']?\s*(?:(?:\.|=)[^\n]*\bjumpmaster\b|\][^\[]*?\bjumpmaster\b)"#
                    : #"(?i)\bjumpmaster\b"#
                if text.range(of: pattern, options: .regularExpression) != nil { return true }
            }
        }
        return false
    }

    enum Result: String, Sendable {
        case added = "The client accepted the registration. Reconnect and check the tools."
        case review = "Jumpmaster may already be configured. Check the client before adding it again."
        case failed = "Registration could not be verified. Check the client before trying the command manually."
    }

    func register(using tool: URL) async -> Result {
        guard client.cli != nil, tool == executable else { return .failed }
        guard !needsReview else { return .review }
        let child = Process()
        child.executableURL = tool
        child.arguments = arguments
        child.currentDirectoryURL = home
        var env = environment
        env["PATH"] = tool.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        child.environment = env
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return .failed }
        for _ in 0..<200 {
            if !child.isRunning {
                return child.terminationReason == .exit && child.terminationStatus == 0 && needsReview ? .added : .failed
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
        if child.isRunning { child.terminate() }
        return .failed
    }
}
