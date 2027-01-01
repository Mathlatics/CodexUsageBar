import AppKit
import Combine
import SwiftUI

@main
struct CodexUsageBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { appDelegate.openAdvancedSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let systemSelectionPadding: CGFloat = 8
    private let outerPadding: CGFloat = 8
    private let store = UsageStore()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var storeObserver: AnyCancellable?
    private var inspectionWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let hostingController = NSHostingController(
            rootView: UsagePopoverView(
                availableHeight: { [weak self] in
                    let screen = self?.statusItem?.button?.window?.screen ?? NSScreen.main
                    return (screen?.visibleFrame.height ?? 760) - 40
                },
                onHeightChange: { [weak self] height in
                    self?.resizePopover(to: height)
                }
            ).environmentObject(store)
        )
        popover.contentViewController = hostingController
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = statusItem
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.controlSize = .large
            button.sendAction(on: [.leftMouseUp])
        }
        updateStatusButton()

        storeObserver = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.updateStatusButton()
            }
        }
        if CommandLine.arguments.contains("--api-demo") {
            store.apiStore.showDemo()
            store.apiStore.showDetails()
        } else if CommandLine.arguments.contains("--api-settings") {
            store.apiStore.showSettings()
        }
        if CommandLine.arguments.contains("--show-panel") {
            // Host the exact popover view in a stable window for visual inspection.
            // Normal launches still use only the transient menu-bar popover.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Codex 用量面板"
            window.isReleasedWhenClosed = false
            inspectionWindow = window
            window.contentViewController = NSHostingController(rootView: UsagePopoverView(onHeightChange: { [weak self] height in
                guard let window = self?.inspectionWindow else { return }
                let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
                window.setContentSize(NSSize(width: 380, height: height))
                window.setFrameTopLeftPoint(topLeft)
            }).environmentObject(store))
            window.center(); window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func openAdvancedSettings() { store.showAdvancedSettings() }

    private func resizePopover(to height: CGFloat) {
        let size = NSSize(width: 380, height: height)
        guard popover.contentSize != size else { return }
        let window = popover.isShown ? popover.contentViewController?.view.window : nil
        let topLeft = window.map { NSPoint(x: $0.frame.minX, y: $0.frame.maxY) }
        // Resize immediately at the existing menu-bar anchor. Native popover
        // animation otherwise competes with SwiftUI's measured-height update.
        let animates = popover.animates
        popover.animates = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            popover.contentSize = size
            window?.contentView?.layoutSubtreeIfNeeded()
            if let window, let topLeft {
                window.setFrameTopLeftPoint(topLeft)
            }
        }
        popover.animates = animates
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown, let button = statusItem?.button { togglePopover(button) }
        return true
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            store.refreshVisiblePanel()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            keepStatusButtonHighlighted(sender)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem?.button?.highlight(false)
    }

    private func keepStatusButtonHighlighted(_ button: NSStatusBarButton) {
        button.highlight(true)
        // The status button's mouse tracking can clear its pressed appearance
        // after the action returns. Reapply it on the next run-loop turn while
        // the popover remains visible, matching a native status-item menu.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.popover.isShown else { return }
            self.statusItem?.button?.highlight(true)
        }
    }

    private func updateStatusButton() {
        guard let statusItem, let button = statusItem.button else { return }
        let image = MenuBarLabelImage.make(text: store.menuBarText)
        // NSStatusItem adds selection padding outside the requested length.
        // Compensate for the status item's system selection padding while
        // preserving the tuned outer spacing around the complete label.
        statusItem.length = max(
            1,
            image.size.width - systemSelectionPadding * 2 + outerPadding * 2
        )
        button.image = image
        button.toolTip = "Codex 用量：\(store.menuBarText)"
        button.setAccessibilityLabel("Codex 用量：\(store.menuBarText)")
    }
}

/// Renders the icon and quota into one template image. `MenuBarExtra` otherwise
/// applies its own image/title spacing and ignores most custom stack padding.
private enum MenuBarLabelImage {
    private static let iconSide: CGFloat = 17
    private static let iconTextGap: CGFloat = 5
    private static let trailingPercentTrim: CGFloat = 1
    // The 17 pt icon stays unchanged; the taller canvas contributes about
    // 2.5 pt of transparent space above and below it.
    private static let canvasHeight: CGFloat = 22

    static func make(text: String) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.black
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let trailingTrim = text.hasSuffix("%") ? trailingPercentTrim : 0
        let canvasWidth = iconSide + iconTextGap + ceil(textSize.width) - trailingTrim
        let image = NSImage(
            size: NSSize(width: canvasWidth, height: canvasHeight),
            flipped: false
        ) { _ in
            CodexMenuBarIcon.image.draw(
                in: NSRect(
                    x: 0,
                    y: (canvasHeight - iconSide) / 2,
                    width: iconSide,
                    height: iconSide
                ),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            let textOrigin = NSPoint(
                x: iconSide + iconTextGap,
                y: floor((canvasHeight - textSize.height) / 2)
            )
            (text as NSString).draw(at: textOrigin, withAttributes: attributes)
            return true
        }
        image.isTemplate = true
        return image
    }
}
