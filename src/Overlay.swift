import Cocoa
import ScreenCaptureKit
import Vision
import CryptoKit

let maxOverlayPNGBytes = 2_000_000

struct Overlay: Encodable {
    let id: CGWindowID
    let lines: [String]
    let png: String?
    let messages: [Reply]
    var image_omitted_reason: String? = nil
    var image_bytes: Int? = nil
}

func encodeOverlayPNG(_ image: CGImage, limit: Int = maxOverlayPNGBytes) -> (png: String?, omittedReason: String?, byteCount: Int?) {
    guard let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        return (nil, "encoding_failed", nil)
    }
    if bytes.count > limit {
        return (nil, "exceeds_2mb_limit", bytes.count)
    }
    return (bytes.base64EncodedString(), nil, nil)
}

// Skydive puts its replies in transparent annotation windows on each display.
// Crop the transparent border before OCR so small text retains its resolution.
func crop(_ image: CGImage) -> CGImage? { cropWithBounds(image)?.image }

private func cropWithBounds(_ image: CGImage) -> (image: CGImage, bounds: CGRect)? {
    let w = image.width, h = image.height
    guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let frame = CGRect(x: 0, y: 0, width: w, height: h)
    context.draw(image, in: frame)
    var left = w, right = -1, top = h, bottom = -1
    var intensity = 0, opacity = 0
    for y in 0..<h {
        let row = pixels.advanced(by: y * w * 4)
        for x in 0..<w where row[x * 4 + 3] > 32 {
            let pixel = row.advanced(by: x * 4)
            intensity += Int(pixel[0]) + 2 * Int(pixel[1]) + Int(pixel[2])
            opacity += Int(pixel[3])
            left = min(left, x)
            right = max(right, x)
            top = min(top, y)
            bottom = max(bottom, y)
        }
    }
    guard left <= right, top <= bottom else { return nil }
    let box = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        .insetBy(dx: -16, dy: -16).intersection(frame)
    context.setBlendMode(.destinationOver)
    // Text switches between black and white. Measure premultiplied RGB
    // against alpha so the same crop works with either appearance.
    context.setFillColor(CGColor(gray: intensity < 2 * opacity ? 0.98 : 0.06, alpha: 1))
    context.fill(frame)
    guard let result = context.makeImage()?.cropping(to: box) else { return nil }
    return (result, box)
}

func recognize(_ image: CGImage) throws -> [String] { try observations(image).map { $0.text } }

struct TextLine {
    let text: String
    let box: CGRect
}

// A display can contain many drawings in a single transparent window.
// Only the opaque ID and text leave the process. Clients cannot supply points.
struct Reply: Encodable {
    let message_id: String
    let lines: [String]
    let boxes: [CGRect]
    enum CodingKeys: CodingKey { case message_id, lines }

    static func group(_ text: [TextLine], snapshot: String) -> [Reply] {
        var groups: [[TextLine]] = []
        for line in text.sorted(by: { $0.box.minY < $1.box.minY }) {
            let candidates = groups.indices.filter { i in
                let prev = groups[i].last!.box
                let gap = line.box.minY - prev.maxY
                return abs(groups[i][0].box.minX - line.box.minX) <= 20 &&
                    gap >= -3 && gap <= max(18, min(prev.height, line.box.height) * 1.25)
            }
            if candidates.count == 1 { groups[candidates[0]].append(line) }
            else { groups.append([line]) }
        }
        return groups.map { group in
            let key = snapshot + group.map { String(describing: $0.box) + $0.text }.joined(separator: "\n")
            let id = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            return Reply(message_id: id, lines: group.map { $0.text }, boxes: group.map { $0.box })
        }
    }

    func acceptsButton(at point: CGPoint) -> Bool {
        guard let first = boxes.first else { return false }
        return (-36...12).contains(point.x - first.minX) && (-50...4).contains(point.y - first.minY)
    }
}

private func observations(_ image: CGImage) throws -> [TextLine] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.automaticallyDetectsLanguage = true
    let supported = Set((try? request.supportedRecognitionLanguages()) ?? ["en-US"])
    let preferred = ["en-US", "zh-Hans", "zh-Hant", "ja-JP", "ko-KR"]
    let languages = preferred.filter { supported.contains($0) }
    request.recognitionLanguages = languages.isEmpty ? ["en-US"] : languages
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return (request.results ?? []).compactMap { result in
        guard let line = result.topCandidates(1).first?.string else { return nil }
        return TextLine(text: line, box: result.boundingBox)
    }
}

private func processOverlay(shot: CGImage, windowID: CGWindowID, windowFrame: CGRect,
                            pid: pid_t, images: Bool) throws -> Overlay? {
    guard let (image, bounds) = cropWithBounds(shot) else { return nil }
    let sx = windowFrame.width / Double(shot.width), sy = windowFrame.height / Double(shot.height)
    let text = try observations(image).map { line in
        // Vision uses a bottom-left origin. AX and ScreenCaptureKit use top-left.
        let r = line.box
        return TextLine(text: line.text, box: CGRect(
            x: windowFrame.minX + (bounds.minX + r.minX * bounds.width) * sx,
            y: windowFrame.minY + (bounds.minY + (1 - r.maxY) * bounds.height) * sy,
            width: r.width * bounds.width * sx, height: r.height * bounds.height * sy))
    }
    let pixels = image.dataProvider?.data
    let digest = pixels.map { SHA256.hash(data: $0 as Data).description }
    let snapshot = "\(pid)/\(windowID)/\(windowFrame)/\(bounds)/\(digest ?? "")"
    let messages = digest == nil ? [] : Reply.group(text, snapshot: snapshot)
    let lines = text.map { $0.text }
    let encoded = images ? encodeOverlayPNG(image) : (png: nil, omittedReason: nil, byteCount: nil)
    return Overlay(id: windowID, lines: lines, png: encoded.png, messages: messages,
                   image_omitted_reason: encoded.omittedReason, image_bytes: encoded.byteCount)
}

func readOverlays(pid: pid_t, images: Bool) async throws -> [Overlay] {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    var results: [Overlay] = []
    for window in content.windows where window.owningApplication?.processID == pid &&
        window.owningApplication?.bundleIdentifier == "com.openai.sky.dive" &&
        window.windowLayer == 102 && (window.title ?? "").isEmpty {
        try Task.checkCancellation()
        guard window.frame.width > 0, window.frame.height > 0 else { continue }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let options = SCStreamConfiguration()
        let scale = min(Double(filter.pointPixelScale), 5120 / max(window.frame.width, window.frame.height))
        options.width = max(1, Int(window.frame.width * scale))
        options.height = max(1, Int(window.frame.height * scale))
        options.showsCursor = false
        options.ignoreShadowsSingleWindow = true
        options.shouldBeOpaque = false
        options.backgroundColor = CGColor.clear
        let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options)
        let windowID = window.windowID
        let frame = window.frame
        if let overlay = try await Task.detached(priority: .userInitiated, operation: {
            try processOverlay(shot: shot, windowID: windowID, windowFrame: frame, pid: pid, images: images)
        }).value {
            results.append(overlay)
        }
    }
    return results
}
