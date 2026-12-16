import Foundation

@main enum FocusCheck {
    static func main() {
        // A positive first responder can recover a stale false field flag.
        // Absent evidence and any conflicting evidence must stop the probe.
        precondition(InputCheck.focused(flag: false, matchingWindow: true, matchingField: true))
        precondition(InputCheck.focused(flag: true, matchingWindow: nil, matchingField: nil))
        precondition(!InputCheck.focused(flag: true, matchingWindow: false, matchingField: true))
        precondition(!InputCheck.focused(flag: true, matchingWindow: true, matchingField: false))
        precondition(!InputCheck.focused(flag: false, matchingWindow: nil, matchingField: nil))

        func check(_ frames: [(String?, Bool)], keys expected: [String], error: String? = nil) {
            var keys: [String] = []
            var index = 0
            do {
                let cleared = try InputCheck.probe(sendSpace: { keys.append("space") }, observe: {
                    let (text, placeholder) = frames[min(index, frames.count - 1)]
                    index += 1
                    return (index, text, placeholder)
                }, deleteSpace: { keys.append("delete") }, wait: {})
                precondition(error == nil && cleared == frames.count)
            } catch let failure as BridgeError {
                precondition(error == failure.code)
            } catch { preconditionFailure("unexpected failure") }
            precondition(keys == expected)
        }

        let both = ["space", "delete"]
        let empty = ("", true)
        let space = (" ", false)
        check([space, empty], keys: both)
        check([empty, (" ", true), space, space, ("", false), empty], keys: both)
        check([empty], keys: ["space"], error: "input_unverified")
        check([(" ", true)], keys: ["space"], error: "input_unverified")
        check([("my draft", false)], keys: ["space"], error: "focus_changed")
        check([(nil, false)], keys: ["space"], error: "focus_changed")
        check([space, (nil, false)], keys: both, error: "focus_changed")
        check([space, ("new draft", false)], keys: both, error: "focus_changed")
        check([space], keys: both, error: "input_unverified")
        print("Verified focus conflicts, delayed editing, draft protection and one-shot probe keys.")
    }
}
