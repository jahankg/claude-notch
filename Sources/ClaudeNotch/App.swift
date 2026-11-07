import AppKit
import SwiftUI

/// ClaudeNotch: a lowkey Dynamic Island for Claude on macOS.
///
///   ClaudeNotch                 run normally (menu bar icon, island over the notch)
///   ClaudeNotch --demo          also loop through every state
///   ClaudeNotch --show <state>  hold one state (working | done | permission) for development
///   ClaudeNotch --render <dir>  write a PNG of each state and quit (no screen recording needed)
@main
enum ClaudeNotchMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Accessory: no Dock icon and no app menu, like an LSUIElement app.
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = NotchModel()
    private var window: NotchWindowController?
    private var demo: DemoDriver?
    private var statusItem: NSStatusItem?
    private var demoItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            StillRenderer.renderAll(to: URL(fileURLWithPath: args[i + 1]))
            NSApp.terminate(nil)
            return
        }

        // Nothing to answer yet: the buttons just close the card.
        model.onAllow = { [weak self] in self?.model.set(.idle) }
        model.onDeny = { [weak self] in self?.model.set(.idle) }

        window = NotchWindowController(model: model)
        demo = DemoDriver(model: model)
        setUpStatusItem()

        if args.contains("--demo") { toggleDemo() }
        if let i = args.firstIndex(of: "--show"), i + 1 < args.count {
            switch args[i + 1] {
            case "working": model.set(.working(step: "Thinking…", progress: nil, startedAt: Date()))
            case "done": model.set(.done)
            case "permission":
                model.set(.permission(title: "Claude wants to access a folder", detail: "~/Downloads"))
            default: print("unknown state \(args[i + 1])")
            }
        }
    }

    // MARK: - Menu bar item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "ClaudeNotch")

        let menu = NSMenu()
        let demoItem = NSMenuItem(title: "Demo", action: #selector(toggleDemo), keyEquivalent: "d")
        demoItem.target = self
        menu.addItem(demoItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit ClaudeNotch", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
        self.demoItem = demoItem
    }

    @objc private func toggleDemo() {
        guard let demo else { return }
        if demo.isRunning { demo.stop() } else { demo.start() }
        demoItem?.state = demo.isRunning ? .on : .off
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
