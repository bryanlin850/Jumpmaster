import Foundation

@main enum ToolCatalogCheck {
    static func main() throws {
        let path = URL(filePath: CommandLine.arguments[1])
        let catalog = try ToolCatalog.load(from: path)
        let groups = catalog.groups(matching: "")
        precondition(groups.map(\.category) == [.tasks, .replies, .session])
        precondition(groups.flatMap(\.items).map(\.name).sorted() == catalog.tools.map(\.name).sorted())
        precondition(catalog.tools.count == 10)
        for tool in catalog.tools {
            precondition(tool.guide.example?.isEmpty == false && !tool.description.isEmpty)
            precondition(tool.guide.requiresConfirmation == (tool.name == "jumpmaster_reset"))
            let schema = tool.inputSchema
            precondition(schema.orderedNames.sorted() == schema.properties.keys.sorted())
            precondition(schema.orderedNames.starts(with: schema.required ?? []))
            precondition(schema.properties.values.allSatisfy { $0.description?.isEmpty == false })
        }
        let byName = Dictionary(uniqueKeysWithValues: catalog.tools.map { ($0.name, $0.inputSchema) })
        precondition(byName["jumpmaster_run"]?.required == ["instruction"])
        precondition(byName["jumpmaster_run"]?.properties["wait_seconds"]?.details == "Integer  ·  0–90  ·  Default 25")
        precondition(byName["jumpmaster_read"]?.properties["include_images"]?.default?.label == "false")
        precondition(byName["jumpmaster_reset"]?.properties["action"]?.enum == ["stop_orphan", "restart_idle"])
        precondition(byName["jumpmaster_hide"]?.orderedNames == [])
        precondition(catalog.groups(matching: "  vErIfY_INpUt ").flatMap(\.items).map(\.name) == ["jumpmaster_open"])
        precondition(catalog.groups(matching: "no such command").isEmpty)
        precondition(ToolGuide.forTool("future_tool").requiresConfirmation == nil)
        print("Verified the tool browser against all ten packaged definitions, parameters, examples and approvals.")
    }
}
