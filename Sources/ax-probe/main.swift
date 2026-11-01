// ax-probe: a small Accessibility probe for ClaudeNotch.
//
// Answers one question: what can we see (and press) inside the Claude desktop
// chat app through the macOS Accessibility API?
//
// Usage:
//   swift run ax-probe dump            # write the full AX tree to probe-output/tree-<time>.txt
//   swift run ax-probe watch           # log state changes live (responding / done / permission)
//   swift run ax-probe press "Allow"   # try pressing a button by its title (only while a prompt is showing)
//
// The terminal running this needs Accessibility permission:
// System Settings > Privacy & Security > Accessibility.

import AppKit
import ApplicationServices
import Foundation

// MARK: - Config

let claudeBundleIDs = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]

/// Button titles that mean Claude is still generating.
let respondingMarkers = ["stop response", "stop generating", "stop"]
/// Button titles that appear on tool / permission prompts.
let permissionMarkers = ["allow once", "allow always", "always allow", "allow for this chat", "allow", "deny", "don't allow"]

// MARK: - AX helpers

func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
    return value as? T
}

func children(_ el: AXUIElement) -> [AXUIElement] {
    attr(el, kAXChildrenAttribute as String) ?? []
}

struct Node {
    let element: AXUIElement
    let depth: Int
    let role: String
    let subrole: String
    let title: String
    let desc: String
    let value: String
    let ident: String

    var label: String {
        [title, desc, value].first { !$0.isEmpty } ?? ""
    }

    init(_ el: AXUIElement, depth: Int) {
        element = el
        self.depth = depth
        role = attr(el, kAXRoleAttribute as String) ?? ""
        subrole = attr(el, kAXSubroleAttribute as String) ?? ""
        title = attr(el, kAXTitleAttribute as String) ?? ""
        desc = attr(el, kAXDescriptionAttribute as String) ?? ""
        let raw: CFTypeRef? = attr(el, kAXValueAttribute as String)
        value = (raw as? String).map { String($0.prefix(120)) } ?? ""
        ident = attr(el, kAXIdentifierAttribute as String) ?? ""
    }

    var line: String {
        var parts = [String(repeating: "  ", count: depth) + role]
        if !subrole.isEmpty { parts.append("[\(subrole)]") }
        if !ident.isEmpty { parts.append("#\(ident)") }
        if !title.isEmpty { parts.append("title=\"\(title)\"") }
        if !desc.isEmpty { parts.append("desc=\"\(desc)\"") }
        if !value.isEmpty { parts.append("value=\"\(value.replacingOccurrences(of: "\n", with: " "))\"") }
        return parts.joined(separator: " ")
    }
}

func walk(_ el: AXUIElement, depth: Int = 0, maxDepth: Int = 60, visit: (Node) -> Void) {
    let node = Node(el, depth: depth)
    visit(node)
    guard depth < maxDepth else { return }
    for child in children(el) { walk(child, depth: depth + 1, maxDepth: maxDepth, visit: visit) }
}

// MARK: - Find Claude

func findClaude() -> NSRunningApplication? {
    for id in claudeBundleIDs {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first { return app }
    }
    return NSWorkspace.shared.runningApplications.first { $0.localizedName == "Claude" }
}

func claudeElement() -> (NSRunningApplication, AXUIElement) {
    guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) else {
        print("✗ This terminal doesn't have Accessibility permission yet.")
        print("  Grant it in System Settings > Privacy & Security > Accessibility, then run again.")
        exit(1)
    }
    guard let app = findClaude() else {
        print("✗ Claude desktop app isn't running. Open it and try again.")
        exit(1)
    }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    // Claude is an Electron app. Chromium only builds the web-content AX tree
    // when an assistive client asks for it, so flip it on.
    AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    print("✓ Found \(app.localizedName ?? "Claude") pid=\(app.processIdentifier) bundle=\(app.bundleIdentifier ?? "?")")
    return (app, el)
}

// MARK: - State detection

enum ClaudeState: String { case idle, responding, permission }

struct Snapshot {
    var state: ClaudeState = .idle
    var permissionButtons: [String] = []
    var respondingButton: String?
    var permissionText: String?
    var nodeCount = 0
    var buttonLabels: Set<String> = []
}

func snapshot(_ root: AXUIElement) -> Snapshot {
    var snap = Snapshot()
    var recentText: [String] = []
    walk(root) { node in
        snap.nodeCount += 1
        let label = node.label.lowercased().trimmingCharacters(in: .whitespaces)
        if node.role == "AXStaticText" || node.role == "AXHeading", !node.label.isEmpty {
            recentText.append(node.label)
            if recentText.count > 8 { recentText.removeFirst() }
        }
        guard node.role == "AXButton", !label.isEmpty else { return }
        snap.buttonLabels.insert(node.label)
        if respondingMarkers.contains(label) { snap.respondingButton = node.label }
        if permissionMarkers.contains(label) {
            snap.permissionButtons.append(node.label)
            if snap.permissionText == nil { snap.permissionText = recentText.suffix(3).joined(separator: " | ") }
        }
    }
    if !snap.permissionButtons.isEmpty { snap.state = .permission }
    else if snap.respondingButton != nil { snap.state = .responding }
    return snap
}

func ts() -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: Date())
}

// MARK: - Commands

func dump() {
    let (_, root) = claudeElement()
    Thread.sleep(forTimeInterval: 1.0) // give Chromium a moment to build the tree
    var lines: [String] = []
    walk(root) { lines.append($0.line) }
    let dir = URL(fileURLWithPath: "probe-output")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("tree-\(Int(Date().timeIntervalSince1970)).txt")
    try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    let buttons = lines.filter { $0.contains("AXButton") }.count
    print("✓ \(lines.count) elements, \(buttons) buttons → \(file.path)")
    if lines.count < 40 { print("⚠ Very small tree. The web content may not be exposed; try clicking into the Claude window and run again.") }
    let s = snapshot(root)
    print("  Current state: \(s.state.rawValue)")
}

func watch() {
    let (_, root) = claudeElement()
    print("Watching. Send a message in Claude, trigger a tool permission prompt, etc. Ctrl-C to stop.\n")
    var last = ClaudeState.idle
    var startedAt: Date?
    var lastButtons: Set<String>?
    var logLines: [String] = []
    let dir = URL(fileURLWithPath: "probe-output")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let logFile = dir.appendingPathComponent("watch-\(Int(Date().timeIntervalSince1970)).log")

    func log(_ s: String) {
        let line = "[\(ts())] \(s)"
        print(line); logLines.append(line)
        try? logLines.joined(separator: "\n").write(to: logFile, atomically: true, encoding: .utf8)
    }

    // Polling keeps the probe simple; the app itself reacts to AXObserver notifications.
    Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
        let t0 = Date()
        let s = snapshot(root)
        let cost = Int(Date().timeIntervalSince(t0) * 1000)
        // Log button churn so we learn the real titles even if the markers miss them.
        if let prev = lastButtons {
            let added = s.buttonLabels.subtracting(prev), removed = prev.subtracting(s.buttonLabels)
            if !added.isEmpty || !removed.isEmpty {
                log("  Δ buttons +\(added.sorted().map { String($0.prefix(80)) }) -\(removed.sorted().map { String($0.prefix(80)) })  (scan \(cost)ms)")
            }
        }
        lastButtons = s.buttonLabels
        guard s.state != last else { return }
        switch s.state {
        case .responding:
            startedAt = Date()
            log("● RESPONDING  (saw button \"\(s.respondingButton ?? "")\", scan \(cost)ms, \(s.nodeCount) nodes)")
        case .permission:
            log("◆ PERMISSION  buttons=\(s.permissionButtons)  context=\"\(s.permissionText ?? "")\"")
        case .idle:
            if last == .responding || last == .permission {
                let secs = startedAt.map { String(format: "%.1fs", Date().timeIntervalSince($0)) } ?? "?"
                log("✓ DONE  after \(secs)")
            } else {
                log("○ IDLE")
            }
        }
        last = s.state
    }
    RunLoop.main.run()
}

func press(_ title: String) {
    let (_, root) = claudeElement()
    var target: AXUIElement?
    walk(root) { node in
        if target == nil, node.role == "AXButton", node.label.lowercased() == title.lowercased() { target = node.element }
    }
    guard let button = target else {
        print("✗ No button titled \"\(title)\" is visible right now.")
        exit(1)
    }
    let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
    print(result == .success ? "✓ Pressed \"\(title)\"" : "✗ Press failed: AXError \(result.rawValue)")
}

// MARK: - Main

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "dump": dump()
case "watch": watch()
case "press" where args.count >= 2: press(args.dropFirst().joined(separator: " "))
default:
    print("usage: ax-probe dump | watch | press <button title>")
    exit(2)
}
