import SwiftUI

extension LocalClient {
    var logo: ClientLogo {
        switch self {
        case .codex: .codex
        case .claude: .claudeCode
        case .grok: .grok
        case .cursor: .cursor
        case .vscode: .vscode
        case .gemini: .gemini
        }
    }
}

enum ClientLogo: String, CaseIterable, View {
    case claudeDesktop = "claude-color"
    case claudeCode = "claudecode-color"
    case codex = "codex-color"
    case grok, cursor, vscode
    case gemini = "geminicli-color"

    // Always load from the app, including when the client isn't installed.
    private static let images: [Self: NSImage] = {
        var images = [Self: NSImage]()
        for logo in allCases {
            if let path = Bundle.main.url(forResource: logo.rawValue, withExtension: "png", subdirectory: "ClientLogos"),
               let image = NSImage(contentsOf: path) {
                images[logo] = image
            }
        }
        return images
    }()

    var body: some View {
        if let image = Self.images[self] {
            Image(nsImage: image)
                .renderingMode(self == .grok || self == .cursor ? .template : .original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .accessibilityHidden(true)
        }
    }
}
