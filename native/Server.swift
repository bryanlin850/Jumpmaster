import Foundation

enum StdioFrame: Equatable {
    case line(Data)
    case oversized
}

// Cap incoming lines while bytes arrive instead of letting readLine() buffer
// an arbitrarily large message before checking its length.
struct BoundedLineReader {
    static let defaultLimit = 1_048_576
    let limit: Int
    private var buffer: [UInt8] = []
    private var overflowed = false

    init(limit: Int = Self.defaultLimit) {
        self.limit = limit
    }

    private mutating func emit() -> StdioFrame? {
        if overflowed {
            overflowed = false
            return .oversized
        }
        if buffer.last == 13 { buffer.removeLast() }
        guard !buffer.isEmpty else { return nil }
        let data = Data(buffer)
        buffer.removeAll(keepingCapacity: true)
        return .line(data)
    }

    mutating func consume(_ chunk: UnsafeBufferPointer<UInt8>) -> [StdioFrame] {
        var frames: [StdioFrame] = []
        var start = 0
        while start < chunk.count {
            var end = start
            while end < chunk.count && chunk[end] != 10 { end += 1 }
            let sliceCount = end - start
            if !overflowed && sliceCount > 0 {
                if buffer.count + sliceCount > limit {
                    buffer.removeAll(keepingCapacity: false)
                    overflowed = true
                } else {
                    buffer.append(contentsOf: UnsafeBufferPointer(
                        start: chunk.baseAddress!.advanced(by: start), count: sliceCount))
                }
            }
            if end < chunk.count {
                if let frame = emit() { frames.append(frame) }
                start = end + 1
            } else {
                start = end
            }
        }
        return frames
    }

    mutating func finish() -> [StdioFrame] {
        guard overflowed || !buffer.isEmpty else { return [] }
        return emit().map { [$0] } ?? []
    }

    static func stream(fd: Int32, limit: Int = Self.defaultLimit) -> AsyncStream<StdioFrame> {
        AsyncStream { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var reader = BoundedLineReader(limit: limit)
                var chunk = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let count = read(fd, &chunk, chunk.count)
                    if count < 0 && errno == EINTR { continue }
                    if count <= 0 { break }
                    let frames = chunk.withUnsafeBufferPointer { raw in
                        reader.consume(UnsafeBufferPointer(start: raw.baseAddress, count: count))
                    }
                    for frame in frames { continuation.yield(frame) }
                }
                for frame in reader.finish() { continuation.yield(frame) }
                continuation.finish()
            }
        }
    }
}

// Keep stdout writes off @MainActor so a slow MCP client cannot stall
// request cancellation, stop calls, or other in-flight tool work.
final class StdoutWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.jumpmaster.stdout", qos: .userInitiated)
    private let fd: Int32
    private let onError: @Sendable () -> Void
    private var closed = false

    init(fd: Int32 = STDOUT_FILENO, onError: @escaping @Sendable () -> Void = { exit(0) }) {
        self.fd = fd
        self.onError = onError
    }

    func enqueue(_ data: Data) {
        queue.async { [self] in
            guard !closed else { return }
            let ok = data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return true }
                var offset = 0
                while offset < bytes.count {
                    let written = write(fd, base.advanced(by: offset), bytes.count - offset)
                    if written < 0 && errno == EINTR { continue }
                    if written <= 0 { return false }
                    offset += written
                }
                return true
            }
            if !ok {
                closed = true
                onError()
            }
        }
    }

    func drain(timeout: TimeInterval = 2.0) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            final class ResumeOnce: @unchecked Sendable {
                private let lock = NSLock()
                private var continuation: CheckedContinuation<Void, Never>?
                init(_ continuation: CheckedContinuation<Void, Never>) {
                    self.continuation = continuation
                }
                func call() {
                    lock.lock()
                    let target = continuation
                    continuation = nil
                    lock.unlock()
                    target?.resume()
                }
            }
            let once = ResumeOnce(continuation)
            queue.async { once.call() }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                once.call()
            }
        }
    }
}

@MainActor final class Server {
    private let pilot = Pilot()
    private let writer = StdoutWriter()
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
        let frames = BoundedLineReader.stream(fd: STDIN_FILENO)
        for await frame in frames {
            switch frame {
            case .oversized:
                fail(NSNull(), -32700, "Invalid or oversized JSON")
            case .line(let data):
                autoreleasepool { receive(data) }
            }
        }
        for request in requests.values { request.cancel() }
        await writer.drain()
    }

    private func send(_ id: Any, _ result: Object, error: Bool = false) {
        let response: Object = ["jsonrpc": "2.0", "id": id, error ? "error" : "result": result]
        guard var data = try? JSONSerialization.data(withJSONObject: response, options: .withoutEscapingSlashes)
        else { return }
        data.append(10)
        writer.enqueue(data)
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

    private func receive(_ raw: Data) {
        guard raw.count <= BoundedLineReader.defaultLimit,
              let data = try? JSONSerialization.jsonObject(with: raw, options: .fragmentsAllowed)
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
                      "serverInfo": ["name": "jumpmaster-mcp", "version": "1.7.0"],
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
