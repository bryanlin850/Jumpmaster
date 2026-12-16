import Foundation

@MainActor final class Server {
    private let pilot = Pilot()
    private var requests: [String: Task<Void, Never>] = [:]
    private var initialized = false
    private let schema: Object

    init() throws {
        guard let path = Bundle.main.url(forResource: "protocol", withExtension: "json"),
              let schema = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? Object else {
            throw BridgeError("configuration", "Missing MCP tool definitions.")
        }
        self.schema = schema
    }

    func serve() async {
        let lines = AsyncStream<String> { stream in
            DispatchQueue.global(qos: .userInitiated).async {
                while let line = readLine() { stream.yield(line) }
                stream.finish()
            }
        }
        for await line in lines where !line.isEmpty {
            autoreleasepool { receive(line) }
        }
        for request in requests.values { request.cancel() }
    }

    private func send(_ id: Any, _ result: Object, error: Bool = false) {
        let response: Object = ["jsonrpc": "2.0", "id": id, error ? "error" : "result": result]
        guard var data = try? JSONSerialization.data(withJSONObject: response, options: .withoutEscapingSlashes)
        else { return }
        data.append(10)
        do { try FileHandle.standardOutput.write(contentsOf: data) } catch { exit(0) }
    }

    private func fail(_ id: Any, _ code: Int, _ message: String) {
        send(id, ["code": code, "message": message], error: true)
    }

    private func key(_ id: Any) -> String? {
        if let text = id as? String { return "s" + text }
        if let n = id as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let number = id as? Int {
            return "n" + String(number)
        }
        return nil
    }

    private func receive(_ line: String) {
        guard line.utf8.count <= 1_048_576,
              let data = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
        else { return fail(NSNull(), -32700, "Invalid or oversized JSON") }
        guard let object = data as? Object, object["jsonrpc"] as? String == "2.0",
              let method = object["method"] as? String else { return fail(NSNull(), -32600, "Invalid request") }
        let params = object["params"] as? Object ?? [:]
        guard let id = object["id"] else {
            if method == "notifications/cancelled", let number = params["requestId"], let token = key(number) {
                requests[token]?.cancel()
            }
            return
        }
        guard let token = key(id), requests[token] == nil else { return fail(NSNull(), -32600, "Invalid or duplicate id") }
        switch method {
        case "initialize":
            guard let offered = params["protocolVersion"] as? String, let versions = schema["versions"] as? [String],
                  let latest = versions.first else { return fail(id, -32602, "Missing protocol version") }
            initialized = true
            send(id, ["protocolVersion": versions.contains(offered) ? offered : latest,
                      "serverInfo": ["name": "jumpmaster-mcp", "version": "1.6.0"],
                      "capabilities": ["tools": Object()], "instructions": schema["instructions"] ?? ""])
        case "ping": send(id, [:])
        case "tools/list" where initialized: send(id, ["tools": schema["tools"] ?? []])
        case "tools/call" where initialized:
            guard let name = params["name"] as? String, params["arguments"] == nil || params["arguments"] is Object
            else { return fail(id, -32602, "Expected a tool name and object arguments") }
            guard requests.count < 24 || name == "jumpmaster_stop" else { return fail(id, -32000, "Busy") }
            let arguments = params["arguments"] as? Object ?? [:]
            requests[token] = Task {
                defer { requests[token] = nil }
                do {
                    let result = try await pilot.call(name, arguments)
                    send(id, try content(result, error: false))
                } catch is CancellationError {
                    fail(id, -32800, "Request cancelled. Check Skydive before retrying.")
                } catch {
                    let problem = error as? BridgeError ?? BridgeError("native_error", "Check Skydive before retrying.")
                    let result: Object = ["code": problem.code, "message": problem.message]
                    if let message = try? content(result, error: true) { send(id, message) }
                }
            }
        default: fail(id, -32601, initialized ? "Method not found" : "Initialize the MCP connection first")
        }
    }

    private func content(_ data: Object, error: Bool) throws -> Object {
        var result = data
        var blocks = [Object]()
        if let overlays = data["overlays"] as? [Object] {
            result["overlays"] = overlays.map { original in
                var item = original
                if let png = item.removeValue(forKey: "png") as? String {
                    item["image_index"] = blocks.count
                    blocks.append(["type": "image", "data": png, "mimeType": "image/png"])
                }
                return item
            }
        }
        let text = try JSONSerialization.data(withJSONObject: result, options: .withoutEscapingSlashes)
        blocks.insert(["type": "text", "text": String(decoding: text, as: UTF8.self)], at: 0)
        if error { return ["content": blocks, "isError": true] }
        return ["content": blocks, "structuredContent": result]
    }
}
