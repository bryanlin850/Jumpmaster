import SwiftUI

struct ToolBrowser: View {
    var body: some View {
        if let catalog = ToolCatalog.bundled {
            CatalogView(catalog: catalog)
        } else {
            ContentUnavailableView("Tools unavailable", systemImage: "exclamationmark.triangle",
                                   description: Text("Reinstall Jumpmaster to restore its MCP tool definitions."))
        }
    }
}

private struct CatalogView: View {
    let catalog: ToolCatalog
    @SwiftUI.State private var selection: String?
    @SwiftUI.State private var query = ""

    var body: some View {
        let groups = catalog.groups(matching: query)
        let results = groups.flatMap(\.items)
        let selected = results.first { $0.id == selection } ?? results.first
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(groups, id: \.category) { group in
                    Section(group.category.rawValue) {
                        ForEach(group.items) { tool in
                            Label(tool.name, systemImage: tool.guide.symbol)
                                .lineLimit(1).truncationMode(.head)
                                .help(tool.guide.title)
                                .tag(tool.id)
                        }
                    }
                }
            }
            .navigationTitle("MCP Tools")
            .searchable(text: $query, placement: .sidebar, prompt: "Find a tool")
            .onChange(of: results.map(\.id), initial: true) {
                selection = selected?.id
            }
            .frame(minWidth: 224, idealWidth: 236)
            .navigationSplitViewColumnWidth(min: 224, ideal: 236, max: 310)
        } detail: {
            if let selected {
                ToolDetail(tool: selected)
                    .id(selected.id)
            } else {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
}

private struct ToolDetail: View {
    let tool: MCPTool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: tool.guide.symbol)
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 44, height: 44)
                        .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tool.guide.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(tool.name).font(.body.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                Text(tool.description).lineSpacing(2).textSelection(.enabled)
                ApprovalNote(confirmation: tool.guide.requiresConfirmation)
                Divider()
                Parameters(schema: tool.inputSchema)
                if let example = tool.guide.example { ExamplePrompt(prompt: example) }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(26)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .navigationTitle("MCP Tools")
        .navigationSubtitle("Jumpmaster")
    }
}

private struct ApprovalNote: View {
    let confirmation: Bool?

    var body: some View {
        switch confirmation {
        case true:
            Label("Requires your approval on this Mac", systemImage: "hand.raised.fill")
                .font(.callout.weight(.medium)).foregroundStyle(.orange)
        case false:
            Label("No Jumpmaster confirmation. Your client may ask for approval.", systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary)
        case nil:
            Label("Check approval requirements before use.", systemImage: "questionmark.circle")
        }
    }
}

private struct Parameters: View {
    let schema: MCPTool.InputSchema

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Parameters").font(.headline).accessibilityAddTraits(.isHeader)
            if schema.properties.isEmpty {
                Text("No parameters").foregroundStyle(.secondary)
            }
            ForEach(schema.orderedNames, id: \.self) { name in
                if let parameter = schema.properties[name] {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(name).font(.body.monospaced().weight(.medium)).textSelection(.enabled)
                            Spacer()
                            if schema.required?.contains(name) == true {
                                Text("Required").font(.callout.weight(.medium)).foregroundStyle(.tint)
                            } else {
                                Text("Optional").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Text(parameter.details).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        if let description = parameter.description {
                            Text(description).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}

private struct ExamplePrompt: View {
    let prompt: String
    @SwiftUI.State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Example prompt").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(prompt, forType: .string)
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityLabel(copied ? "Prompt copied" : "Copy example prompt")
                .task(id: copied) {
                    if copied {
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                }
            }
            Text(prompt).lineSpacing(2).textSelection(.enabled)
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }
}
