import SwiftUI
import AppKit

struct ClientSheet: View {
    let plan: ClientInstall
    private let tool: URL?
    private let review: Bool
    @Environment(\.dismiss) private var dismiss
    @SwiftUI.State private var busy = false
    @SwiftUI.State private var copied = false
    @SwiftUI.State private var result: String?

    init(_ client: LocalClient) {
        let plan = ClientInstall(client, server: Main.executable)
        self.plan = plan
        self.tool = plan.executable
        self.review = plan.needsReview
    }

    private var editor: URL? {
        guard let link = plan.installURL, let id = plan.client.bundleID,
              let app = NSWorkspace.shared.urlForApplication(toOpen: link),
              Bundle(url: app)?.bundleIdentifier == id else { return nil }
        return app
    }

    private var message: String {
        if let result { return result }
        if review { return ClientInstall.Result.review.rawValue }
        if plan.client.cli != nil {
            return tool.map { "Run the following command with \($0.path)" }
                ?? "CLI not found. Install it first, then copy this command into Terminal."
        }
        return editor == nil ? "Install the editor or merge this entry into its MCP settings."
            : "Review the local server in the editor before accepting."
    }

    private func connect() {
        guard !busy else { return }
        if plan.needsReview { result = ClientInstall.Result.review.rawValue; return }
        if let tool {
            busy = true
            Task {
                let outcome = await plan.register(using: tool)
                result = outcome.rawValue
                busy = false
            }
        } else if let link = plan.installURL, let app = editor {
            busy = true
            NSWorkspace.shared.open([link], withApplicationAt: app, configuration: .init()) { _, issue in
                Task { @MainActor in
                    result = issue == nil ? "Install link sent. Review and confirm in the editor."
                                         : "The editor could not open the link. Use the configuration below."
                    busy = false
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                plan.client.logo.frame(width: 28, height: 28)
                Text("Add to \(plan.client.rawValue)").font(.title2.bold())
            }
            Text("This gives the client access to your signed-in Mac through Skydive. Only add a client you trust.")
            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
            Text(plan.manual)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text("Verify after reconnecting").font(.headline)
                Text(plan.client.verify).font(.callout.monospaced()).textSelection(.enabled)
            }
            HStack {
                Button(copied ? "Copied" : plan.client.cli == nil ? "Copy Config" : "Copy Command") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(plan.manual, forType: .string)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(result == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if result == nil, !review, tool != nil || editor != nil {
                    Button(tool == nil ? "Open Installer…" : "Add Server", action: connect)
                        .buttonStyle(.borderedProminent)
                }
            }
            .disabled(busy)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 430, alignment: .leading)
        .padding(24)
        .interactiveDismissDisabled(busy)
    }
}
