import AppKit
import Combine
import ServiceManagement

/// User preferences, stored in UserDefaults. Everything defaults to the quiet option.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    /// Hovering the idle notch shows plan usage and Claude Code tokens.
    @Published var showUsage: Bool { didSet { d.set(showUsage, forKey: "showUsage") } }
    /// A soft sound when Claude finishes.
    @Published var soundOnDone: Bool { didSet { d.set(soundOnDone, forKey: "soundOnDone") } }
    /// While a Focus is on: no sound and no checkmark. Permission cards still show.
    @Published var respectFocus: Bool { didSet { d.set(respectFocus, forKey: "respectFocus") } }
    /// How long the checkmark stays, in seconds.
    @Published var checkmarkHold: Double { didSet { d.set(checkmarkHold, forKey: "checkmarkHold") } }
    /// How long a Claude Code permission request waits for the notch before
    /// falling back to Claude Code's own prompt, in seconds.
    @Published var permissionWait: Double {
        didSet { d.set(permissionWait, forKey: "permissionWait"); writeHelperConfig() }
    }
    /// Hover shows the start of Claude's latest reply. Off by default (it's chat content).
    @Published var hoverPreview: Bool { didSet { d.set(hoverPreview, forKey: "hoverPreview") } }
    /// Tapping the notch brings that chat or terminal forward.
    @Published var tapToJump: Bool { didSet { d.set(tapToJump, forKey: "tapToJump") } }
    /// Where the island lives: "notch" (the built-in display, or the main display if
    /// there's no notch) or "active" (whichever display has the menu bar's focus).
    @Published var display: String { didSet { d.set(display, forKey: "display") } }

    private init() {
        d.register(defaults: [
            "showUsage": true, "soundOnDone": false, "respectFocus": true, "checkmarkHold": 2.3,
            "permissionWait": 30.0, "hoverPreview": false, "tapToJump": true, "display": "notch",
        ])
        showUsage = d.bool(forKey: "showUsage")
        soundOnDone = d.bool(forKey: "soundOnDone")
        respectFocus = d.bool(forKey: "respectFocus")
        checkmarkHold = d.double(forKey: "checkmarkHold")
        permissionWait = d.double(forKey: "permissionWait")
        hoverPreview = d.bool(forKey: "hoverPreview")
        tapToJump = d.bool(forKey: "tapToJump")
        display = d.string(forKey: "display") ?? "notch"
        writeHelperConfig()
    }

    // MARK: - Launch at login

    /// Only a real ClaudeNotch.app can register itself; `swift run` builds can't.
    var canLaunchAtLogin: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                print("⚠ launch at login: \(error)")
            }
        }
    }

    // MARK: - Shared with the notch-hook helper

    static var helperConfigPath: String { HookServer.directory + "/config.json" }

    /// The helper reads its wait time from here (CLAUDE_NOTCH_WAIT still wins).
    private func writeHelperConfig() {
        let wait = Int(min(max(permissionWait, 5), 55)) // the hook's own timeout is 60 s
        guard let data = try? JSONSerialization.data(withJSONObject: ["wait": wait]) else { return }
        try? FileManager.default.createDirectory(atPath: HookServer.directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: URL(fileURLWithPath: Self.helperConfigPath), options: .atomic)
    }
}
