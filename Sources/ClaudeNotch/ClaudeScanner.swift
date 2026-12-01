import ApplicationServices
import Foundation

/// A permission prompt found on screen in the Claude app, with the buttons we can press.
struct PermissionPrompt {
    var title: String
    var detail: String
    var allowLabel: String
    var denyLabel: String
    let allow: AXUIElement
    let deny: AXUIElement

    func sameContent(as other: PermissionPrompt?) -> Bool {
        guard let other else { return false }
        return title == other.title && detail == other.detail
            && allowLabel == other.allowLabel && denyLabel == other.denyLabel
    }
}

/// Everything one pass over the Claude app's accessibility tree tells us.
///
/// What the signals look like (found with `swift run ax-probe dump` / `watch`):
/// - Generating: an AXButton "Stop response" (chat) or "Stop" (Code tab).
/// - Any session running, even ones not on screen: sidebar buttons like
///   "Greeting Running", "Claude Indicator Notch, Running", "the notch thread — Working".
/// - Current step: transcript buttons like "Using Google Calendar: Creates a calendar event. running".
/// - Waiting on the user: "Awaiting answer" and the "Asking a question" card. ("Needs attention" just
///   means a project thread finished its turn, so it isn't treated as a question.)
/// - Permission prompt: an allow-type button next to a deny-type button, e.g. "Allow" / "Cancel".
struct ClaudeScan {
    /// A conversation row in the sidebar (or the open chat) and what it says about itself.
    struct Session {
        enum Status { case running, needsYou }
        var name: String
        var status: Status
        /// The sidebar row, so tapping the notch can open this chat.
        let row: AXUIElement
        /// A project's sidebar row ("Claude Indicator Notch, Running"): active whenever its
        /// project chat or any of its threads is. Shown only when nothing more specific is.
        var isProjectSummary = false
    }

    /// Whether any Claude window is open; with no window there is nothing to read.
    var hasWindow = false
    /// Title of the page in the frontmost window, used to tell "finished" from "switched chats".
    var pageTitle = ""
    /// "Stop" / "Stop response" is showing in the open chat.
    var hasStopButton = false
    /// Sessions the sidebar says are running or waiting on the user.
    var sessions: [Session] = []
    /// Transcript steps that are still in progress ("Using Google Calendar… running").
    var stepLabels: [String] = []
    /// The open chat shows Claude's "Asking a question" card (Skip / Minimize).
    var isAskingQuestion = false
    /// Every button label on screen, to check whether a session's row is still visible.
    var buttonLabels: Set<String> = []
    var permission: PermissionPrompt?
    /// "Step 2 of 5" from a checklist card in the open chat, as 0...1.
    var progress: Double?
    /// Plan limits read from the composer's usage button and the (always mounted) Usage popover.
    var usage: AppUsage?
    /// Start of Claude's latest reply in the open chat (its "Claude responded: …" heading).
    var lastReply: String?
    /// Thread-card labels ("<thread> — <status>"), logged in --debug to learn new status words.
    var threadLabels: [String] = []
    var nodeCount = 0
    var duration: TimeInterval = 0

    /// The most recent in-progress step, cleaned up for display.
    var step: String? {
        guard var s = stepLabels.last else { return nil }
        if s.hasSuffix(" running") { s = String(s.dropLast(" running".count)) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.—"))
        return s.isEmpty ? nil : s + "…"
    }

    /// Whether a session's row (in any state) is on screen, i.e. we can still see it.
    func canSee(_ name: String) -> Bool {
        buttonLabels.contains { $0 == name || $0.hasPrefix(name + " ") || $0.hasPrefix(name + ",") }
    }
}

/// Reads the Claude app's accessibility tree quickly: one IPC round trip per
/// element (AXUIElementCopyMultipleAttributeValues) and the menu bar skipped.
enum ClaudeScanner {
    private static let attributes = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                     kAXValueAttribute, kAXChildrenAttribute] as CFArray

    /// `offSpaceWindows`: windows found by `WindowFinder` when the app lists none
    /// (Claude's window is on another Space or in full screen).
    static func scan(_ app: AXUIElement, offSpaceWindows: [AXUIElement] = []) -> ClaudeScan {
        let started = Date()
        var result = ClaudeScan()
        var recentText: [String] = []
        var allowButtons: [(String, AXUIElement)] = []
        var denyButtons: [(String, AXUIElement)] = []
        var promptContext: [String]?
        var usageButton: String?
        var usageDepth: Int?
        var usageTexts: [String] = []

        func visit(_ el: AXUIElement, depth: Int) {
            guard depth < 80 else { return }
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 5 else { return }
            result.nodeCount += 1

            // Missing attributes come back as AXValue error objects, so these casts just fail.
            let role = values[0] as? String ?? ""
            if role == "AXMenuBar" { return } // hundreds of menu items, never interesting
            let title = values[1] as? String ?? ""
            let desc = values[2] as? String ?? ""
            let value = values[3] as? String ?? ""
            let label = [title, desc, value].first { !$0.isEmpty } ?? ""

            // Project chats and threads have no Stop button; they show "Claude is working".
            if role == "AXStaticText", label == "Claude is working" { result.hasStopButton = true }
            if role == "AXStaticText" || role == "AXHeading", !label.isEmpty {
                recentText.append(String(label.prefix(300)))
                if recentText.count > 10 { recentText.removeFirst() }
            }
            // A checklist only counts if it's in the reply to your latest message.
            if role == "AXHeading", label.hasPrefix("You said: ") { result.progress = nil }
            if role == "AXHeading", label.hasPrefix("Claude responded: ") {
                result.lastReply = String(label.dropFirst("Claude responded: ".count).prefix(200))
            }
            if role == "AXWindow" { result.hasWindow = true }
            if role == "AXWebArea", result.pageTitle.isEmpty { result.pageTitle = title }
            if role == "AXButton", !label.isEmpty {
                classify(button: label, element: el)
            }
            if role == "AXPopUpButton", label.hasPrefix("Usage: ") { usageButton = label }
            let entersUsage = role == "AXGroup" && title == "Usage" && usageDepth == nil
            if entersUsage { usageDepth = depth }
            if usageDepth != nil, role == "AXStaticText", !label.isEmpty { usageTexts.append(label) }
            for child in values[4] as? [AXUIElement] ?? [] { visit(child, depth: depth + 1) }
            if entersUsage { usageDepth = nil }
        }

        func classify(button label: String, element: AXUIElement) {
            let l = label.lowercased().trimmingCharacters(in: .whitespaces)
            if l == "stop" || l == "stop response" || l == "stop generating" {
                result.hasStopButton = true
            }
            result.buttonLabels.insert(label)
            if l == "asking a question" { result.isAskingQuestion = true }
            if let p = parseStepProgress(label) { result.progress = p }
            if label.contains(" — ") { result.threadLabels.append(label) }
            if let session = parseSession(label, element) {
                result.sessions.append(session)
            } else if label.hasSuffix(" running") {
                // Lower-case "running" is a transcript step; capitalised "Running" is a session row.
                result.stepLabels.append(label)
            }
            if isAllow(l) {
                allowButtons.append((label, element))
                if promptContext == nil { promptContext = recentText }
            } else if isDeny(l) {
                denyButtons.append((label, element))
            }
        }

        for window in children(app) { visit(window, depth: 0) }
        // Hidden app (⌘H): the windows drop out of AXChildren and stop reporting their
        // role, but AXWindows still lists them and their contents stay readable.
        if !result.hasWindow {
            for window in windows(app) {
                let before = result.nodeCount
                visit(window, depth: 0)
                if result.nodeCount - before > 20 { result.hasWindow = true }
            }
        }
        // On another Space or in full screen elsewhere: reach the window by id.
        if !result.hasWindow {
            for window in offSpaceWindows { visit(window, depth: 0) }
        }

        // A prompt needs both an allow-type and a deny-type button on screen.
        if let allow = pickAllow(allowButtons), let deny = pickDeny(denyButtons) {
            let (title, detail) = describePrompt(promptContext ?? recentText)
            result.permission = PermissionPrompt(title: title, detail: detail,
                                                 allowLabel: allow.0, denyLabel: deny.0,
                                                 allow: allow.1, deny: deny.1)
        }
        result.usage = AppUsage.parse(button: usageButton, dialogTexts: usageTexts)
        result.duration = Date().timeIntervalSince(started)
        return result
    }

    /// "… Step 2 of 5: Write the tests" → 0.2 (steps before the current one are done).
    static func parseStepProgress(_ label: String) -> Double? {
        guard let r = label.range(of: #"Step (\d+) of (\d+)"#, options: .regularExpression) else { return nil }
        let nums = label[r].split(separator: " ").compactMap { Int($0) }
        guard nums.count == 2, nums[1] > 0, nums[0] >= 1, nums[0] <= nums[1] else { return nil }
        return Double(nums[0] - 1) / Double(nums[1])
    }

    // MARK: - Session rows

    /// Sidebar rows (and thread cards) carry their status in the label:
    ///   "Greeting Running"                                → running
    ///   "Calendar access request Awaiting answer"         → needs you (Claude asked a question)
    ///   "the notch thread — Working"                      → running (a project thread)
    ///   "the notch thread — Waiting on you" / "— Blocked" → needs you
    ///   "Claude Indicator Notch, Running"                 → running (project summary row)
    ///   "Claude Indicator Notch, 1 thread waiting on you" → needs you (project summary row)
    /// Anything else isn't active: "— Needs attention" / "— Done" / "— Review ready" mean a
    /// thread finished its turn, and the row staying visible is how we see it finish.
    static func parseSession(_ label: String, _ row: AXUIElement) -> ClaudeScan.Session? {
        typealias S = ClaudeScan.Session
        // Project summary rows: "<project>, Running" / "<project>, 2 threads waiting on you".
        if let comma = label.range(of: ", ", options: .backwards) {
            let name = String(label[..<comma.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tail = label[comma.upperBound...].lowercased()
            guard !name.isEmpty else { return nil }
            if tail == "running" { return S(name: name, status: .running, row: row, isProjectSummary: true) }
            if tail.contains("waiting on you") { return S(name: name, status: .needsYou, row: row, isProjectSummary: true) }
        }
        // Project threads: "<thread> — <Status>".
        if let dash = label.range(of: " — ", options: .backwards) {
            let name = String(label[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
            let status = label[dash.upperBound...].lowercased()
            guard !name.isEmpty else { return nil }
            if ["working", "running", "thinking", "in progress"].contains(status) {
                return S(name: name, status: .running, row: row)
            }
            if status.contains("waiting on you") || status.contains("needs your") || status == "blocked"
                || status.contains("awaiting") || status.contains("needs input") {
                return S(name: name, status: .needsYou, row: row)
            }
            return nil
        }
        for (suffix, status) in [(" Running", S.Status.running), (" Awaiting answer", .needsYou)] where label.hasSuffix(suffix) {
            let name = String(label.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : .init(name: name, status: status, row: row)
        }
        return nil
    }

    // MARK: - Permission helpers

    private static func isAllow(_ l: String) -> Bool {
        l == "allow" || l.hasPrefix("allow ") || l.hasPrefix("always allow") || l == "approve"
    }

    private static func isDeny(_ l: String) -> Bool {
        ["deny", "don't allow", "don’t allow", "do not allow", "cancel", "reject", "decline"].contains(l)
    }

    /// Prefer the one-time choice; never pick "always" / "for this chat" style grants.
    private static func pickAllow(_ buttons: [(String, AXUIElement)]) -> (String, AXUIElement)? {
        let lower = { (b: (String, AXUIElement)) in b.0.lowercased() }
        return buttons.first { lower($0) == "allow once" }
            ?? buttons.first { lower($0) == "allow" }
            ?? buttons.first { b in !["always", "session", "chat", "all "].contains { lower(b).contains($0) } }
    }

    private static func pickDeny(_ buttons: [(String, AXUIElement)]) -> (String, AXUIElement)? {
        for want in ["deny", "don't allow", "don’t allow", "do not allow", "reject", "decline", "cancel"] {
            if let b = buttons.first(where: { $0.0.lowercased() == want }) { return b }
        }
        return nil
    }

    /// Pulls a short title and a detail line (usually a path or tool) out of the text above the buttons.
    private static func describePrompt(_ texts: [String]) -> (String, String) {
        let title = texts.last { $0.hasSuffix("?") }
            ?? texts.last { $0.lowercased().contains("allow") || $0.lowercased().contains("wants to") }
            ?? "Claude needs your permission"
        var detail = ""
        let pathPattern = try? NSRegularExpression(pattern: "(~|/)[^\\s\"'“”]+")
        for text in texts.reversed() where text != title {
            let range = NSRange(text.startIndex..., in: text)
            if let m = pathPattern?.firstMatch(in: text, range: range), let r = Range(m.range, in: text) {
                detail = String(text[r]); break
            }
        }
        if detail.isEmpty, let i = texts.lastIndex(of: title), i + 1 < texts.count {
            detail = String(texts[i + 1].prefix(80))
        }
        return (title.trimmingCharacters(in: .whitespacesAndNewlines), detail)
    }

    private static func windows(_ el: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func children(_ el: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }
}
