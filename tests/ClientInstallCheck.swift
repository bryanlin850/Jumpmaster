import AppKit

@main enum ClientInstallCheck {
    static func main() async throws {
        let logos = [ClientLogo.claudeDesktop] + LocalClient.allCases.map(\.logo)
        precondition(logos.count == 7 && Set(logos).count == logos.count)
        for directory in CommandLine.arguments.dropFirst() {
            for logo in logos {
                let path = URL(filePath: directory).appending(path: logo.rawValue + ".png")
                precondition(NSImage(contentsOf: path)?.isValid == true, "Missing logo for " + logo.rawValue)
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "client-check-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let path = root.appending(path: "O'Brien + 名 & 100% #1/Jumpmaster.app/Contents/MacOS/Jumpmaster").path
        for client in LocalClient.allCases {
            let home = root.appending(path: client.rawValue)
            try fm.createDirectory(at: home.appending(path: ".local/bin"), withIntermediateDirectories: true)
            let job = ClientInstall(client, server: path, home: home, environment: ["HOME": home.path, "PATH":"."])
            precondition(!job.needsReview)
            if let cli = client.cli {
                let fixture = home.appending(path: ".local/bin/" + cli)
                let settings = job.settings[0]
                try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
                let toml = settings.pathExtension == "toml"
                let conflict = toml ? "[mcp_servers.\"jumpmaster\"]\n" : #"{"mcpServers":{"jumpmaster":{}}}"#
                try "#!/bin/sh\nprintf '%s' '\(conflict)' > \"\(settings.path)\"\nprintf '%s\\n' \"$@\" > args.txt\n".write(to: fixture, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
                precondition(job.executable == fixture)
                precondition(job.manual.contains(#"O'\''Brien"#))
                let outcome = await job.register(using: fixture)
                precondition(outcome == .added)
                let lines = try String(contentsOf: home.appending(path: "args.txt"), encoding: .utf8)
                    .split(separator: "\n").map(String.init)
                precondition(lines == job.arguments && lines.contains(path) && lines.last == "--connect")
                precondition(lines.prefix(2) == ["mcp", "add"] && lines.contains("jumpmaster"))
                precondition(!lines.contains("--trust"))
                let other = toml ? "[projects.\"/dev/Jumpmaster\"]\n" : #"{"mcpServers":{"other":{}}}"#
                try other.write(to: settings, atomically: true, encoding: .utf8)
                precondition(!job.needsReview)
                try conflict.write(to: settings, atomically: true, encoding: .utf8)
                let duplicate = await job.register(using: fixture)
                precondition(duplicate == .review)
                let original = try String(contentsOf: settings, encoding: .utf8)
                precondition(original == conflict)
            } else {
                let link = job.installURL!
                let params = URLComponents(url: link, resolvingAgainstBaseURL: false)!
                let data: Data
                if client == .cursor {
                    precondition(link.scheme == "cursor" && link.path == "/mcp/install")
                    precondition(params.queryItems?.first?.value == "jumpmaster")
                    data = Data(base64Encoded: params.queryItems!.last!.value!)!
                } else {
                    precondition(link.scheme == "vscode" && link.path == "mcp/install")
                    data = Data(params.query!.utf8)
                }
                let spec = try JSONSerialization.jsonObject(with: data) as! [String:Any]
                precondition(spec["command"] as? String == path && spec["args"] as? [String] == ["--connect"])
                if client == .vscode {
                    precondition(spec["name"] as? String == "jumpmaster" && spec["type"] as? String == "stdio")
                }
                let config = try JSONSerialization.jsonObject(with: Data(job.manual.utf8)) as! [String:Any]
                let key = client == .cursor ? "mcpServers" : "servers"
                precondition((config[key] as? [String:[String:Any]])?["jumpmaster"]?["command"] as? String == path)
                let receiver = NSWorkspace.shared.urlForApplication(toOpen: link).flatMap { Bundle(url:$0)?.bundleIdentifier }
                print(client.rawValue, "install link decoded. Expected handler available:", receiver == client.bundleID)
            }
        }
        print("Verified seven distinct client logos, client arguments, quoting, duplicate prevention and editor links.")
    }
}
