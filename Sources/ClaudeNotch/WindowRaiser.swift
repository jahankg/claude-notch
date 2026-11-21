import AppKit
import ApplicationServices

/// Brings an app forward and, when it can, the one window whose title matches.
enum WindowRaiser {
    private static let queue = DispatchQueue(label: "claude-notch.raise", qos: .userInitiated)

    static func raise(app: NSRunningApplication, titleContaining hint: String) {
        let pid = app.processIdentifier
        queue.async {
            if !hint.isEmpty, AXIsProcessTrusted(), let window = window(pid: pid, matching: hint) {
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            DispatchQueue.main.async { app.activate() }
        }
    }

    private static func window(pid: pid_t, matching hint: String) -> AXUIElement? {
        let el = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        let needle = hint.lowercased()
        return windows.first { w in
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return (t as? String)?.lowercased().contains(needle) == true
        }
    }
}
