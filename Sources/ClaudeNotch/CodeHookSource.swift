import AppKit

/// Claude Code sessions (CLI, VS Code extension, the desktop app's Code tab),
/// reported through hooks via `HookServer`.
///
///   UserPromptSubmit → running ("Thinking…")
///   PreToolUse       → running, step text ("Running npm test", "Editing App.swift")
///   PermissionRequest→ permission card; Allow / Deny goes back to Claude Code
///   Notification     → "waiting for your input" shows as needs-you
///   Stop             → done (checkmark)
///   SessionEnd       → gone
@MainActor
final class CodeHookSource {
    static let sourceName = "code"

    private let hub: ActivityHub
    private var sessions: [String: Tracked] = [:]
    private var sweepTimer: Timer?

    private struct Tracked {
        var name: String
        var host: String
        var termProgram: String
        var status: ActiveSession.Status
        var step: String?
        var progress: Double?
        var preview: String?
        var startedAt: Date
        var lastEvent: Date
        var prompt: (title: String, detail: String)?
        var waiting: HookServer.Connection?
    }

    init(hub: ActivityHub) {
        self.hub = hub
        // Sessions that went quiet (crashed, killed terminal) fade out after 15 minutes.
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sweep() }
        }
    }

    func handle(_ message: HookServer.Message) {
        let e = message.event
        let id = e["session_id"] as? String ?? "unknown"
        let event = e["hook_event_name"] as? String ?? ""
        let cwd = e["cwd"] as? String ?? ""
        let now = Date()
        if debugLogging { log("hook \(event) from \(message.host) session \(id.prefix(8)) in \((cwd as NSString).lastPathComponent)") }

        var t = sessions[id] ?? Tracked(name: cwd.isEmpty ? "Claude Code" : (cwd as NSString).lastPathComponent,
                                        host: message.host, termProgram: message.termProgram,
                                        status: .running, startedAt: now, lastEvent: now)
        t.lastEvent = now
        if AppSettings.shared.hoverPreview, let path = e["transcript_path"] as? String,
           let reply = Self.lastReply(transcript: path) {
            t.preview = reply
        }

        switch event {
        case "UserPromptSubmit":
            if t.status != .running || sessions[id] == nil { t.startedAt = now }
            t.status = .running
            t.step = "Thinking…"
            t.progress = nil
            dropPrompt(&t)
        case "PreToolUse":
            t.status = .running
            let tool = e["tool_name"] as? String ?? ""
            let input = e["tool_input"] as? [String: Any] ?? [:]
            t.step = Self.describe(tool: tool, input: input)
            if tool == "TodoWrite", let p = Self.todoProgress(input) { t.progress = p }
            dropPrompt(&t)
        case "PermissionRequest":
            dropPrompt(&t)
            t.status = .permission
            t.prompt = Self.prompt(tool: e["tool_name"] as? String ?? "", input: e["tool_input"] as? [String: Any] ?? [:])
            t.waiting = message.connection
            // The helper gave up (its wait ran out): Claude Code is showing its own prompt now.
            message.connection?.onClosed = { [weak self] in
                Task { @MainActor in self?.promptClosed(id: id) }
            }
        case "Notification":
            let kind = e["notification_type"] as? String ?? ""
            let text = (e["message"] as? String ?? "").lowercased()
            if t.status != .permission,
               kind == "idle_prompt" || text.contains("waiting for your input") || text.contains("idle") {
                t.status = .needsYou
            }
        case "Stop":
            dropPrompt(&t)
            sessions[id] = nil
            hub.finished(name: t.name)
            publish()
            return
        case "SessionEnd":
            dropPrompt(&t)
            sessions[id] = nil
            publish()
            return
        default:
            break
        }
        sessions[id] = t
        publish()
    }

    // MARK: - Permission

    private func answer(id: String, allow: Bool) {
        guard var t = sessions[id], let conn = t.waiting else { return }
        conn.reply(allow: allow)
        if debugLogging { log("answered \(allow ? "allow" : "deny") for \(t.name)") }
        t.waiting = nil
        t.prompt = nil
        t.status = .running
        t.step = allow ? "Continuing…" : "Denied"
        sessions[id] = t
        publish()
    }

    private func promptClosed(id: String) {
        guard var t = sessions[id], t.status == .permission else { return }
        t.waiting = nil
        t.prompt = nil
        // Still waiting on the user, just in Claude Code's own prompt now.
        t.status = .needsYou
        sessions[id] = t
        publish()
    }

    private func dropPrompt(_ t: inout Tracked) {
        t.waiting?.finish()
        t.waiting = nil
        t.prompt = nil
    }

    private func sweep() {
        let cutoff = Date().addingTimeInterval(-15 * 60)
        let before = sessions.count
        sessions = sessions.filter { $0.value.lastEvent > cutoff || $0.value.waiting?.isOpen == true }
        if sessions.count != before { publish() }
    }

    // MARK: - Publishing

    private func publish() {
        let list: [ActiveSession] = sessions.map { id, t in
            var s = ActiveSession(id: "code:\(id)", name: t.name, source: "Code · \(t.host)",
                                  status: t.status, step: t.step, startedAt: t.startedAt)
            s.progress = t.progress
            s.preview = t.preview
            if t.status == .permission, let p = t.prompt, t.waiting != nil {
                s.permission = .init(title: p.title, detail: p.detail) { [weak self] allow in
                    self?.answer(id: id, allow: allow)
                }
            } else if t.status == .permission {
                s.status = .needsYou
            }
            let term = t.termProgram, host = t.host, folder = t.name
            s.open = { Self.bringForward(host: host, termProgram: term, folder: folder) }
            return s
        }
        hub.update(source: Self.sourceName, sessions: list)
    }

    /// Brings the app this session runs in to the front, and if one of its windows
    /// mentions the project folder (VS Code and most terminals put it in the title), that window.
    static func bringForward(host: String, termProgram: String, folder: String) {
        let ids: [String]
        switch host {
        case "Desktop": ids = ["com.anthropic.claudefordesktop"]
        case "VS Code": ids = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"] // VS Code, Cursor
        default:
            ids = [
                "Apple_Terminal": "com.apple.Terminal", "iTerm.app": "com.googlecode.iterm2",
                "WarpTerminal": "dev.warp.Warp-Stable", "ghostty": "com.mitchellh.ghostty",
                "vscode": "com.microsoft.VSCode",
            ][termProgram].map { [$0] } ?? ["com.apple.Terminal"]
        }
        for id in ids {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                WindowRaiser.raise(app: app, titleContaining: folder)
                return
            }
        }
    }

    // MARK: - Progress and preview

    /// Claude Code's todo list as 0...1 (completed / total).
    static func todoProgress(_ input: [String: Any]) -> Double? {
        guard let todos = input["todos"] as? [[String: Any]], !todos.isEmpty else { return nil }
        let done = todos.filter { $0["status"] as? String == "completed" }.count
        return Double(done) / Double(todos.count)
    }

    /// The first line of Claude's latest text reply, from the tail of the session transcript.
    static func lastReply(transcript path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        guard let data = try? h.readToEnd() else { return nil }
        for line in data.split(separator: 0x0A).reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for block in content.reversed() where block["type"] as? String == "text" {
                let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let first = text.split(separator: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    return String(first.prefix(200))
                }
            }
        }
        return nil
    }

    // MARK: - Wording

    /// Short step text for the hover line.
    static func describe(tool: String, input: [String: Any]) -> String {
        let file = ((input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String).map { ($0 as NSString).lastPathComponent }
        switch tool {
        case "Bash":
            let cmd = (input["description"] as? String) ?? (input["command"] as? String ?? "")
            return "Running " + String(cmd.split(separator: "\n").first ?? "a command").prefix(60)
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return "Editing \(file ?? "a file")"
        case "Read": return "Reading \(file ?? "a file")"
        case "Grep", "Glob": return "Searching the code"
        case "WebFetch", "WebSearch": return "Searching the web"
        case "Task", "Agent": return "Running a subagent"
        case "TodoWrite": return "Updating the plan"
        default:
            if tool.hasPrefix("mcp__") {
                let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
                return "Using " + parts.dropFirst().joined(separator: " ")
            }
            return "Using \(tool)"
        }
    }

    /// Title and detail line for the permission card.
    static func prompt(tool: String, input: [String: Any]) -> (title: String, detail: String) {
        let path = (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String
        switch tool {
        case "Bash":
            let cmd = (input["command"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
            return ("Claude Code wants to run a command", String(cmd.prefix(200)))
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            return ("Claude Code wants to edit a file", path ?? "")
        case "Read":
            return ("Claude Code wants to read a file", path ?? "")
        case "WebFetch":
            return ("Claude Code wants to fetch a page", input["url"] as? String ?? "")
        default:
            return ("Claude Code wants to use \(describe(tool: tool, input: input).replacingOccurrences(of: "Using ", with: ""))",
                    path ?? "")
        }
    }
}
