// ax-probe: a small Accessibility probe for ClaudeNotch.
//
// Answers one question: what can we see inside the Claude desktop
// chat app through the macOS Accessibility API?
//
// Usage:
//   swift run ax-probe dump            # write the full AX tree to probe-output/tree-<time>.txt
//
// The terminal running this needs Accessibility permission:
// System Settings > Privacy & Security > Accessibility.

import AppKit
import ApplicationServices
import Foundation

// MARK: - Config

let claudeBundleIDs = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]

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
}

// MARK: - Main

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "dump": dump()
default:
    print("usage: ax-probe dump")
    exit(2)
}
