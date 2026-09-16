import AppKit

/// Loads the verified transparent Codex SVG rendered during app packaging.
/// Marking the image as a template lets macOS match neighbouring status icons.
enum CodexMenuBarIcon {
    static let image: NSImage = {
        guard let url = Bundle.main.url(forResource: "CodexMenuBarIcon", withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            return NSImage(
                systemSymbolName: "chevron.left.forwardslash.chevron.right",
                accessibilityDescription: "Codex"
            ) ?? NSImage()
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()
}
