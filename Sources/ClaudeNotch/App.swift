import AppKit
import Combine
import SwiftUI

/// ClaudeNotch: a lowkey Dynamic Island for Claude on macOS.
///
///   ClaudeNotch                 run normally (menu bar icon, island over the notch)
///   ClaudeNotch --demo          also loop through every state
///   ClaudeNotch --show <state>  hold one state (working | done | permission) for development
///   ClaudeNotch --render <dir>  write a PNG of each state and quit (no screen recording needed)
///   ClaudeNotch --install-hooks <settings.json>    add the Claude Code hooks to that file and quit
///   ClaudeNotch --uninstall-hooks <settings.json>  remove them and quit
///   ClaudeNotch --settings      open the Settings window at launch
///   ClaudeNotch --debug         log every scan and state change (includes chat titles; nothing is saved)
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
    private var accessItem: NSMenuItem?
    private let hotKeys = PermissionHotKeys()
    private var stateWatch: AnyCancellable?

    /// Live activity from Claude; shown unless the demo or --show is in control.
    private let hub = ActivityHub()
    private var desktop: ClaudeDesktopSource?
    private var code: CodeHookSource?
    private let hookServer = HookServer()
    private var hooksItem: NSMenuItem?
    private let settings = AppSettings.shared
    private let settingsWindow = SettingsWindowController()
    private let usage = UsageStore()
    private let focus = FocusWatcher()
    private var settingsWatch: AnyCancellable?
    private var live: (NotchState, [SessionSummary]) = (.idle, [])
    private var pinned = false
    private var isLive: Bool { !pinned && !(demo?.isRunning ?? false) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            StillRenderer.renderAll(to: URL(fileURLWithPath: args[i + 1]))
            NSApp.terminate(nil)
            return
        }

        for (flag, install) in [("--install-hooks", true), ("--uninstall-hooks", false)] {
            if let i = args.firstIndex(of: flag), i + 1 < args.count {
                let url = URL(fileURLWithPath: args[i + 1])
                do {
                    if install { try HookInstaller.installHelper() }
                    let backup = install ? try HookInstaller.install(into: url) : try HookInstaller.uninstall(from: url)
                    print("✓ \(install ? "installed into" : "removed from") \(url.path)" + (backup.map { " (backup: \($0.path))" } ?? ""))
                } catch {
                    print("✗ \(error)")
                }
                exit(0)
            }
        }

        debugLogging = args.contains("--debug")

        // Notch buttons (and ⌃⌥A / ⌃⌥D) answer the real prompt when live.
        model.onAllow = { [weak self] in
            guard let self else { return }
            if debugLogging { log("Allow tapped") }
            if self.isLive { self.hub.respond(allow: true) } else { self.model.set(.idle) }
        }
        model.onDeny = { [weak self] in
            guard let self else { return }
            if debugLogging { log("Deny tapped") }
            if self.isLive { self.hub.respond(allow: false) } else { self.model.set(.idle) }
        }
        model.onTap = { [weak self] in
            guard let self, self.isLive, self.settings.tapToJump else { return }
            self.hub.openMostUrgent()
        }

        // ⌃⌥A / ⌃⌥D exist only while a permission card is on screen.
        hotKeys.onAllow = { [weak self] in self?.model.onAllow() }
        hotKeys.onDeny = { [weak self] in self?.model.onDeny() }
        stateWatch = model.$state.sink { [weak self] state in
            guard let self else { return }
            if case .permission = state { self.hotKeys.register() } else { self.hotKeys.unregister() }
        }

        window = NotchWindowController(model: model)
        demo = DemoDriver(model: model)
        setUpStatusItem()

        // Settings that change how the hub and the notch behave.
        hub.holdTime = { [weak self] in self?.settings.checkmarkHold ?? 2.3 }
        hub.isQuiet = { [weak self] in
            guard let self else { return false }
            return self.settings.respectFocus && self.focus.isFocused
        }
        hub.onFinished = { [weak self] _ in
            guard let self, self.settings.soundOnDone, !self.hub.isQuiet() else { return }
            Self.doneSound?.play()
        }
        focus.start()
        usage.onChange = { [weak self] snapshot in self?.model.usage = snapshot }
        model.usage = usage.snapshot
        settingsWatch = settings.objectWillChange.sink { [weak self] in
            // objectWillChange fires before the new value lands.
            DispatchQueue.main.async { self?.applySettings() }
        }
        applySettings()
        settingsWindow.toggleHooks = { [weak self] in self?.toggleHooks() }

        hub.onChange = { [weak self] state, sessions in
            guard let self else { return }
            self.live = (state, sessions)
            if debugLogging { log("state → \(state)  sessions: \(sessions.map { "\($0.name)[\($0.status)]" })") }
            if self.isLive { self.model.set(state, sessions: sessions) }
        }
        let desktop = ClaudeDesktopSource(hub: hub)
        desktop.onTrustChange = { [weak self] trusted in self?.accessItem?.isHidden = trusted }
        desktop.onUsage = { [weak self] in self?.usage.updateApp($0) }
        self.desktop = desktop
        desktop.start()

        // Claude Code (CLI, VS Code, Code tab) talks to us through hooks.
        let code = CodeHookSource(hub: hub)
        self.code = code
        hookServer.onMessage = { [weak code] in code?.handle($0) }
        do { try hookServer.start() } catch { print("⚠ couldn't open \(HookServer.socketPath): \(error)") }

        if args.contains("--demo") { toggleDemo() }
        if args.contains("--settings") { openSettings() }
        if let i = args.firstIndex(of: "--show"), i + 1 < args.count {
            pinned = true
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
        let access = NSMenuItem(title: "Allow Accessibility Access…", action: #selector(requestAccess), keyEquivalent: "")
        access.target = self
        access.isHidden = desktop?.isTrusted ?? AXIsProcessTrusted()
        menu.addItem(access)
        accessItem = access
        let hooks = NSMenuItem(title: "", action: #selector(toggleHooks), keyEquivalent: "")
        hooks.target = self
        menu.addItem(hooks)
        hooksItem = hooks
        refreshHooksItem()
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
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

    @objc private func openSettings() {
        settingsWindow.show()
    }

    /// A short, quiet sound for "done" (only when turned on in Settings).
    private static let doneSound: NSSound? = {
        let sound = NSSound(named: "Tink")
        sound?.volume = 0.35
        return sound
    }()

    private func applySettings() {
        model.usageEnabled = settings.showUsage
        model.previewEnabled = settings.hoverPreview
        usage.setEnabled(settings.showUsage)
        window?.reposition()
    }

    @objc private func toggleDemo() {
        guard let demo else { return }
        if demo.isRunning {
            demo.stop()
            model.set(live.0, sessions: live.1) // back to what Claude is actually doing
        } else {
            demo.start()
        }
        demoItem?.state = demo.isRunning ? .on : .off
    }

    /// Asks macOS for Accessibility access (needed to read the Claude app).
    @objc private func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private func refreshHooksItem() {
        hooksItem?.title = HookInstaller.isInstalled() ? "Uninstall Claude Code Hooks…" : "Install Claude Code Hooks…"
    }

    /// Adds or removes our hooks in ~/.claude/settings.json, after asking.
    @objc private func toggleHooks() {
        let installed = HookInstaller.isInstalled()
        let alert = NSAlert()
        alert.messageText = installed ? "Remove ClaudeNotch's Claude Code hooks?" : "Connect Claude Code to the notch?"
        alert.informativeText = installed
            ? "Removes only ClaudeNotch's entries from ~/.claude/settings.json. A backup is saved next to it."
            : "Adds hooks to ~/.claude/settings.json so Claude Code in the terminal, VS Code and the Claude app's Code tab shows up in the notch, and permission prompts can be answered from it. Your existing hooks are kept and a backup is saved next to the file. If ClaudeNotch isn't running, the hooks do nothing."
        alert.addButton(withTitle: installed ? "Remove" : "Install")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            if installed {
                try HookInstaller.uninstall()
            } else {
                try HookInstaller.installHelper()
                try HookInstaller.install()
            }
        } catch {
            let failure = NSAlert(error: error)
            failure.runModal()
        }
        refreshHooksItem()
    }

    @objc private func quit() {
        hookServer.stop()
        NSApp.terminate(nil)
    }
}
