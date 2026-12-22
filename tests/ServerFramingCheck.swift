import Foundation

@main enum ServerFramingCheck {
    static func main() async throws {
        // 1. BoundedLineReader: chunk splits, CRLF, exact limit, oversized recovery, EOF flush.
        var reader = BoundedLineReader(limit: 8)
        func feed(_ bytes: [UInt8]) -> [StdioFrame] {
            bytes.withUnsafeBufferPointer { reader.consume($0) }
        }
        precondition(feed(Array("{\"a\":1}".utf8)) == [])
        precondition(feed(Array("\r\n\n".utf8)) == [.line(Data("{\"a\":1}".utf8))])
        precondition(feed(Array("12345678\n".utf8)) == [.line(Data("12345678".utf8))])
        precondition(feed(Array("12345".utf8)) == [])
        precondition(feed(Array("6789".utf8)) == [])
        precondition(feed(Array("xxxx\nok\n".utf8)) == [.oversized, .line(Data("ok".utf8))])
        precondition(feed(Array("tail".utf8)) == [])
        precondition(reader.finish() == [.line(Data("tail".utf8))])
        precondition(feed(Array("123456789".utf8)) == [])
        precondition(reader.finish() == [.oversized])

        // 2. BoundedLineReader.stream over a real pipe.
        var inPipe: [Int32] = [0, 0]
        precondition(pipe(&inPipe) == 0)
        let payload = Array("1234567890\nhi\n".utf8)
        _ = payload.withUnsafeBytes { write(inPipe[1], $0.baseAddress, $0.count) }
        close(inPipe[1])
        var received: [StdioFrame] = []
        for await frame in BoundedLineReader.stream(fd: inPipe[0], limit: 8) {
            received.append(frame)
        }
        close(inPipe[0])
        precondition(received == [.oversized, .line(Data("hi".utf8))])

        // 3. StdoutWriter: FIFO ordering off @MainActor and clean drain.
        var outPipe: [Int32] = [0, 0]
        precondition(pipe(&outPipe) == 0)
        let writer = StdoutWriter(fd: outPipe[1], onError: {})
        for i in 0..<25 {
            writer.enqueue(Data("msg-\(i)\n".utf8))
        }
        await writer.drain()
        close(outPipe[1])
        let outputData = FileHandle(fileDescriptor: outPipe[0], closeOnDealloc: true).readDataToEndOfFile()
        let lines = String(decoding: outputData, as: UTF8.self).split(separator: "\n").map(String.init)
        precondition(lines == (0..<25).map { "msg-\($0)" })

        // 4. StdoutWriter reports write errors via onError instead of crashing.
        var errPipe: [Int32] = [0, 0]
        precondition(pipe(&errPipe) == 0)
        close(errPipe[0])
        signal(SIGPIPE, SIG_IGN)
        let failed = ManagedFlag()
        let brokenWriter = StdoutWriter(fd: errPipe[1], onError: { failed.set() })
        brokenWriter.enqueue(Data("hello\n".utf8))
        await brokenWriter.drain()
        close(errPipe[1])
        precondition(failed.value)

        print("Verified bounded stdio framing and off-MainActor stdout writer.")
    }
}

private final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var state = false
    func set() { lock.lock(); state = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return state }
}
