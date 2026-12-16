import Foundation

// The server and this read-only reference share the exact same bundled schema.
// Only presentation details and example prompts live outside the protocol.
struct ToolCatalog: Decodable {
    let tools: [MCPTool]

    static func load(from url: URL) throws -> ToolCatalog {
        let catalog = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard !catalog.tools.isEmpty, Set(catalog.tools.map(\.name)).count == catalog.tools.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return catalog
    }

    static let bundled = Bundle.main.url(forResource: "protocol", withExtension: "json")
        .flatMap { try? load(from: $0) }

    func groups(matching query: String) -> [(category: ToolGuide.Category, items: [MCPTool])] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = tools.filter { tool in
            filter.isEmpty || [tool.name, tool.guide.title, tool.guide.category.rawValue, tool.description]
                .contains(where: { $0.localizedCaseInsensitiveContains(filter) })
                || tool.inputSchema.properties.keys.contains(where: { $0.localizedCaseInsensitiveContains(filter) })
        }
        return ToolGuide.Category.allCases.compactMap { category in
            let items = matches.filter { $0.guide.category == category }
            return items.isEmpty ? nil : (category, items)
        }
    }
}

struct MCPTool: Decodable, Identifiable {
    let name: String
    let description: String
    let inputSchema: InputSchema
    var id: String { name }
    var guide: ToolGuide { ToolGuide.forTool(name) }

    struct InputSchema: Decodable {
        let properties: [String: Parameter]
        let required: [String]?

        var orderedNames: [String] {
            let first = required ?? []
            return first + properties.keys.filter { !first.contains($0) }.sorted()
        }
    }

    struct Parameter: Decodable {
        let type: String
        let description: String?
        let format: String?
        let minimum, maximum, minLength, maxLength: Int?
        let `enum`: [String]?
        let `default`: DefaultValue?

        enum DefaultValue: Decodable {
            case flag(Bool), number(Int), text(String)

            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
                else if let number = try? value.decode(Int.self) { self = .number(number) }
                else { self = .text(try value.decode(String.self)) }
            }

            var label: String {
                switch self {
                case .flag(let flag): String(flag)
                case .number(let number): String(number)
                case .text(let text): text
                }
            }
        }

        var details: String {
            var parts = [format == "uuid" ? "UUID" : type.capitalized]
            if let minimum, let maximum { parts.append("\(minimum)–\(maximum)") }
            if let minLength, let maxLength { parts.append("\(minLength)–\(maxLength) UTF-16 units") }
            if let options = self.enum { parts.append(options.joined(separator: " or ")) }
            if let value = self.default { parts.append("Default \(value.label)") }
            return parts.joined(separator: "  ·  ")
        }
    }
}

struct ToolGuide {
    enum Category: String, CaseIterable {
        case tasks = "Tasks", replies = "Replies", session = "Session", other = "Other"
    }

    let category: Category
    let title: String
    let symbol: String
    let example: String?
    let requiresConfirmation: Bool?

    private init(_ category: Category, _ title: String, _ symbol: String, _ example: String?,
                 confirmation: Bool? = false) {
        self.category = category
        self.title = title
        self.symbol = symbol
        self.example = example
        self.requiresConfirmation = confirmation
    }

    static func forTool(_ name: String) -> ToolGuide {
        switch name {
        case "jumpmaster_run":
            Self(.tasks, "Start a task", "play.fill",
                 "Use Skydive to open Calculator, multiply 173 by 19, and show me the result.")
        case "jumpmaster_steer":
            Self(.tasks, "Steer a task", "arrow.triangle.turn.up.right.diamond",
                 "Ask Skydive to pause before saving the file and show me a preview first.")
        case "jumpmaster_wait":
            Self(.tasks, "Wait for a result", "clock",
                 "Wait up to 30 seconds for our current Skydive task and tell me what changed.")
        case "jumpmaster_stop":
            Self(.tasks, "Stop a task", "stop.fill",
                 "Stop the Skydive task you started in this chat.")
        case "jumpmaster_read":
            Self(.replies, "Read visible replies", "text.viewfinder",
                 "Read the Skydive replies on my screen and summarize them.")
        case "jumpmaster_hide":
            Self(.replies, "Hide Skydive", "eye.slash",
                 "Hide the Skydive panel and its replies for now. Keep them for later.")
        case "jumpmaster_dismiss":
            Self(.replies, "Dismiss one reply", "xmark.circle",
                 "Close only the Skydive reply that says READY 742. Leave the others visible.")
        case "jumpmaster_status":
            Self(.session, "Check status", "waveform.path.ecg",
                 "Is Skydive busy? Check how long it has been occupied and whether the owner is connected.")
        case "jumpmaster_open":
            Self(.session, "Open the composer", "macwindow",
                 "Open Skydive and verify that its text box can accept keyboard input without sending a task.")
        case "jumpmaster_reset":
            Self(.session, "Recover Skydive", "arrow.clockwise",
                 "If Skydive is idle and the composer is empty, ask me to approve a restart on my Mac.",
                 confirmation: true)
        default:
            // Still show new tools, without assuming their approval policy.
            Self(.other, name, "wrench.and.screwdriver", nil, confirmation: nil)
        }
    }
}
