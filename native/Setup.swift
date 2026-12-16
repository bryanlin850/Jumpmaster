import SwiftUI
import Cocoa

struct SetupApp: App {
    var body: some Scene {
        Window("Jumpmaster", id: "setup") {
            SetupView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands { CommandGroup(replacing: .newItem) {} }

        Window("MCP Tools", id: "tools") {
            ToolBrowser()
                .frame(minWidth: 730, minHeight: 490)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .defaultSize(width: 820, height: 600)
        .defaultPosition(.center)
        .keyboardShortcut("t", modifiers: [.command, .shift])
    }
}

private struct AccessRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let action: String
    let request: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 23)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).foregroundStyle(.secondary).font(.callout)
            }
            Spacer(minLength: 8)
            if granted {
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon).font(.callout.weight(.medium)).foregroundStyle(.green)
            } else {
                Button(action, action: request)
            }
        }.padding(.vertical, 12)
    }
}

private struct SetupView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @SwiftUI.State private var status = Composer().state
    @SwiftUI.State private var selectedClient: LocalClient?
    @SwiftUI.State private var copied = false
    @SwiftUI.State private var error: String?
    @AppStorage("monitorTasks") private var monitorTasks = false

    private func settings(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + anchor) else { return }
        NSWorkspace.shared.open(url)
    }

    private func refresh() { status = Composer().state }

    private func connectClaude() {
        guard let url = Bundle.main.url(forResource: "Jumpmaster-MCP", withExtension: "mcpb"),
              let claude = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else {
            error = "Install Claude Desktop or use Copy Config for another MCP client."
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: claude, configuration: .init()) { _, issue in
            if issue != nil { Task { @MainActor in error = "Open Jumpmaster-MCP.mcpb in Claude Desktop." } }
        }
    }

    private var access: some View {
        VStack(spacing: 0) {
            AccessRow(symbol: "macwindow", title: "Skydive",
                      detail: status.installed ? "Installed on this Mac" : "Set up text control in ChatGPT first.",
                      granted: status.installed, action: "Open ChatGPT") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.chat") {
                    NSWorkspace.shared.openApplication(at: url, configuration: .init())
                } else { error = "Install ChatGPT for Mac and set up Skydive." }
            }
            Divider()
            AccessRow(symbol: "accessibility", title: "Accessibility",
                      detail: "Send instructions and stop active tasks.",
                      granted: status.accessibility, action: "Allow…") {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                settings("Privacy_Accessibility")
            }
            Divider()
            AccessRow(symbol: "text.viewfinder", title: "Screen Recording",
                      detail: "Read replies from Skydive’s on-screen text.",
                      granted: status.screenRecording, action: "Allow…") {
                if !CGRequestScreenCaptureAccess() { settings("Privacy_ScreenCapture") }
                refresh()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 2)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary, lineWidth: 0.75))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 13) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 62, height: 62)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Jumpmaster").font(.system(size: 24, weight: .bold))
                    Text("Unofficial MCP for Skydive").foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    openWindow(id: "tools")
                } label: {
                    Label("View MCP Tools", systemImage: "list.bullet.rectangle")
                }
                .controlSize(.large)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Access on this Mac").font(.headline)
                    Spacer()
                    Button(action: refresh) { Label("Refresh", systemImage: "arrow.clockwise") }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).help("Check access again")
                }
                access
                if !status.accessibility || !status.screenRecording {
                    Text("Enable Jumpmaster in System Settings, then reopen the app and reconnect your client.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Track task completion").fontWeight(.medium)
                    Text("Preview • Match new requests in Skydive’s local database.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Track task completion", isOn: $monitorTasks).labelsHidden().toggleStyle(.switch)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Connect a client").font(.headline)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(Main.config(), forType: .string)
                    } label: {
                        Label(copied ? "Copied" : "Copy Config", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .task(id: copied) {
                        if copied { try? await Task.sleep(for: .seconds(2)); copied = false }
                    }
                }
                Text("Only connect clients you trust to control this Mac. Use one connection per client.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(action: connectClaude) {
                    HStack(spacing: 8) {
                        ClientLogo.claudeDesktop.frame(width: 20, height: 20)
                        Text("Install in Claude Desktop…").fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Install the Jumpmaster extension in Claude Desktop")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(LocalClient.allCases) { client in
                        Button {
                            selectedClient = client
                        } label: {
                            HStack(spacing: 7) {
                                client.logo.frame(width: 18, height: 18)
                                Text(client.rawValue)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .help("Review setup for \(client.rawValue)")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .frame(width: 470, alignment: .leading)
        .padding(.horizontal, 26).padding(.top, 15).padding(.bottom, 26)
        .onAppear { NSApplication.shared.activate() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
        .sheet(item: $selectedClient) { ClientSheet($0) }
        .alert("Couldn’t open the app", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }
}
