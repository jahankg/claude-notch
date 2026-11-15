import Foundation

/// Adds (or removes) ClaudeNotch's hooks in a Claude Code settings.json.
///
/// - Backs the file up first (settings.json.bak-<timestamp>).
/// - Merges: existing hooks are never touched, and running it twice adds nothing.
/// - Uninstall removes only entries whose command is our helper.
enum HookInstaller {
    static let helperPath = HookServer.directory + "/bin/notch-hook"
    /// What goes in settings.json (Claude Code runs it through a shell, so ~ works).
    static let command = "~/.claude-notch/bin/notch-hook"
    static var defaultSettings: URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/.claude/settings.json")
    }

    /// Events we listen to, and whether the entry takes a tool matcher.
    private static let events: [(name: String, matcher: Bool, timeout: Int?)] = [
        ("UserPromptSubmit", false, nil),
        ("PreToolUse", true, nil),
        ("PermissionRequest", true, 60), // the helper waits up to 30 s for the notch
        ("Notification", false, nil),
        ("Stop", false, nil),
        ("SessionEnd", false, nil),
    ]

    /// Copies the helper next to the socket so settings.json has a stable path.
    static func installHelper() throws {
        let built = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("notch-hook")
        let dest = URL(fileURLWithPath: helperPath)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: built, to: dest)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
    }

    /// Returns the backup's location (nil if there was no settings file yet).
    @discardableResult
    static func install(into settings: URL = defaultSettings) throws -> URL? {
        var root = try read(settings)
        let backup = try backUp(settings)
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for e in events {
            var entries = hooks[e.name] as? [[String: Any]] ?? []
            if entries.contains(where: isOurs) { continue }
            var hook: [String: Any] = ["type": "command", "command": command]
            if let t = e.timeout { hook["timeout"] = t }
            var entry: [String: Any] = ["hooks": [hook]]
            if e.matcher { entry["matcher"] = "*" }
            entries.append(entry)
            hooks[e.name] = entries
        }
        root["hooks"] = hooks
        try write(root, to: settings)
        return backup
    }

    @discardableResult
    static func uninstall(from settings: URL = defaultSettings) throws -> URL? {
        var root = try read(settings)
        guard var hooks = root["hooks"] as? [String: Any] else { return nil }
        let backup = try backUp(settings)
        for (name, value) in hooks {
            guard var entries = value as? [[String: Any]] else { continue }
            entries.removeAll(where: isOurs)
            hooks[name] = entries.isEmpty ? nil : entries
        }
        root["hooks"] = hooks.isEmpty ? nil : hooks
        try write(root, to: settings)
        return backup
    }

    static func isInstalled(in settings: URL = defaultSettings) -> Bool {
        guard let root = try? read(settings), let hooks = root["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { ($0 as? [[String: Any]])?.contains(where: isOurs) == true }
    }

    // MARK: - Helpers

    private static func isOurs(_ entry: [String: Any]) -> Bool {
        (entry["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String ?? "").contains("notch-hook") }
    }

    private static func read(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.isEmpty { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile) // not a JSON object: leave it alone
        }
        return obj
    }

    private static func write(_ root: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    private static func backUp(_ url: URL) throws -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let backup = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).bak-\(stamp)")
        try FileManager.default.copyItem(at: url, to: backup)
        return backup
    }
}
