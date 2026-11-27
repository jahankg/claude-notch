import AppKit
import SwiftUI

/// The Settings window, opened from the ✦ menu. This is the one window ClaudeNotch
/// ever brings to the front, and only because you asked for it.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    var hooksInstalled: () -> Bool = { HookInstaller.isInstalled() }
    var toggleHooks: () -> Void = {}

    func show() {
        if window == nil {
            let view = SettingsView(settings: .shared, hooksInstalled: hooksInstalled, toggleHooks: toggleHooks)
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "ClaudeNotch Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let hooksInstalled: () -> Bool
    let toggleHooks: () -> Void
    @State private var hooksOn = false
    @State private var loginOn = false

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { loginOn },
                    set: { settings.launchAtLogin = $0; loginOn = settings.launchAtLogin }))
                    .disabled(!settings.canLaunchAtLogin)
                if !settings.canLaunchAtLogin {
                    note("Available when running the bundled ClaudeNotch.app.")
                }
                Picker("Show on", selection: $settings.display) {
                    Text("The notch (or main display)").tag("notch")
                    Text("The display I'm using").tag("active")
                }
                note("Displays without a notch get a small floating pill under the menu bar.")
            }

            Section("Notch") {
                Toggle("Show usage when hovering the notch", isOn: $settings.showUsage)
                Toggle("Preview Claude's latest line on hover", isOn: $settings.hoverPreview)
                note("Off by default: it puts chat text on screen.")
                Toggle("Tap the notch to jump to the chat or terminal", isOn: $settings.tapToJump)
                HStack {
                    Text("Checkmark stays for")
                    Slider(value: $settings.checkmarkHold, in: 1...6, step: 0.5)
                    Text(String(format: "%.1f s", settings.checkmarkHold)).monospacedDigit().frame(width: 44)
                }
            }

            Section("Quiet") {
                Toggle("Play a soft sound when Claude finishes", isOn: $settings.soundOnDone)
                Toggle("Respect Focus and Do Not Disturb", isOn: $settings.respectFocus)
                note("While a Focus is on: no sound and no checkmark. Permission cards still show.")
            }

            Section("Claude Code") {
                HStack {
                    Text("Permission card waits")
                    Slider(value: $settings.permissionWait, in: 10...55, step: 5)
                    Text("\(Int(settings.permissionWait)) s").monospacedDigit().frame(width: 44)
                }
                note("After that, Claude Code shows its own prompt as usual.")
                HStack {
                    Text(hooksOn ? "Hooks installed in ~/.claude/settings.json" : "Hooks not installed")
                    Spacer()
                    Button(hooksOn ? "Uninstall…" : "Install…") {
                        toggleHooks()
                        hooksOn = hooksInstalled()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            hooksOn = hooksInstalled()
            loginOn = settings.launchAtLogin
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary)
    }
}
