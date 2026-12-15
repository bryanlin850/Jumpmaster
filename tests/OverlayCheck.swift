import Cocoa

@main enum OverlayCheck {
    static func main() throws {
        _ = NSApplication.shared
        // Skydive renders text on transparency in both system appearances.
        for ink in [NSColor.clear, NSColor.black, NSColor.white] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 120,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let bounds = CGRect(x: 0, y: 0, width: 480, height: 120)
            NSGraphicsContext.current!.cgContext.clear(bounds)
            if ink == .clear {
                NSGraphicsContext.restoreGraphicsState()
                precondition(crop(rep.cgImage!) == nil, "Empty windows must be skipped.")
                continue
            }
            let text = "MAPLE 7428"
            (text as NSString).draw(at: CGPoint(x: 42, y: 32), withAttributes: [
                .font: NSFont.systemFont(ofSize: 40, weight: .medium), .foregroundColor: ink
            ])
            NSGraphicsContext.restoreGraphicsState()
            guard let image = crop(rep.cgImage!) else { print("Ink was discarded."); exit(1) }
            let detected = try recognize(image)
            precondition(image.width < 480 && image.height < 120)
            guard detected.contains(text) else { print("Low contrast or unexpected OCR", detected); exit(1) }
        }
        print("Verified transparent windows and black and white overlay text.")
        let left = TextLine(text: "one", box: CGRect(x: 92, y: 89, width: 76, height: 17))
        let right = TextLine(text: "two", box: CGRect(x: 372, y: 65, width: 100, height: 18))
        let next = TextLine(text: "three", box: CGRect(x: 373, y: 98, width: 80, height: 16))
        let lines = [right, left, next]
        let messages = Reply.group(lines, snapshot: "first")
        precondition(messages.map(\.lines) == [["two", "three"], ["one"]])
        precondition(messages[0].message_id != messages[1].message_id)
        precondition(messages[0].message_id == Reply.group(lines, snapshot: "first")[0].message_id)
        precondition(messages[0].message_id != Reply.group(lines, snapshot: "new")[0].message_id)
        precondition(messages[0].acceptsButton(at: CGPoint(x: 366, y: 36)))
        precondition(!messages[1].acceptsButton(at: CGPoint(x: 366, y: 36)))
        let encoded = String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
        precondition(!encoded.contains("boxes") && encoded.contains("message_id"))
        print("Verified multiline groups, snapshot IDs and erase-button targeting.")
    }
}
