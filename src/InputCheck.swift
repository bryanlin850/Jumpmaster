import Foundation

// The check knows no instructions and has no way to send Return. Both the
// diagnostic and real submissions run it under the same reservation.
enum InputCheck {
    static let changed = BridgeError("focus_changed", "The Skydive editor or activity changed. No instruction was sent. Inspect the composer before retrying.")

    static func focused(flag: Bool, matchingWindow: Bool?, matchingField: Bool?) -> Bool {
        matchingWindow != false && (matchingField ?? flag)
    }

    // The caller returns nil text for any identity, focus or safety mismatch.
    // Finish this short reversible check even if cancellation arrives after
    // Space. The caller checks cancellation again before touching real text.
    static func probe<T>(sendSpace: () throws -> Void, observe: () -> (T, String?, Bool),
                         deleteSpace: () throws -> Void, wait: () -> Void) throws -> T {
        try sendSpace()
        var deleting = false
        for _ in 0..<12 {
            wait()
            let (snapshot, text, placeholder) = observe()
            guard let text, text == "" || text == " " else { throw changed }
            if !deleting && text == " " && !placeholder {
                try deleteSpace()
                deleting = true
            } else if deleting && text.isEmpty && placeholder {
                return snapshot
            }
        }
        throw BridgeError("input_unverified", "Skydive did not confirm the keyboard check. No instruction was sent. Inspect the field for a remaining test space. Do not retry or restart automatically.")
    }
}
