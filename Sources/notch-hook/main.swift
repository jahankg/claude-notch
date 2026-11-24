// notch-hook: the bridge between Claude Code hooks and the ClaudeNotch app.
//
// Claude Code runs this for each hook event with the event JSON on stdin.
// We forward it to the app over ~/.claude-notch/notch.sock. For PermissionRequest
// we wait (default 30 s, CLAUDE_NOTCH_WAIT) for the notch's Allow / Deny.
//
// Rule number one: never get in Claude Code's way. If the app isn't running, the
// socket is missing, or anything goes wrong, exit 0 straight away with no output,
// and Claude Code carries on exactly as if this hook didn't exist.

import Darwin
import Foundation

let input = FileHandle.standardInput.readDataToEndOfFile()
guard let event = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else { exit(0) }
let eventName = event["hook_event_name"] as? String ?? ""
let isPermission = eventName == "PermissionRequest"

// MARK: - Connect (or quietly give up)

let socketPath = NSHomeDirectory() + "/.claude-notch/notch.sock"
let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { exit(0) }
var noSigPipe: Int32 = 1
setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
let pathBytes = Array(socketPath.utf8)
guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { exit(0) }
withUnsafeMutableBytes(of: &addr.sun_path) { buf in
    for (i, b) in pathBytes.enumerated() { buf[i] = b }
}
let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
guard connected == 0 else { exit(0) } // app not running: behave as if we weren't here

// MARK: - Where is this Claude Code running?

/// Walks up the parent processes looking for the app that hosts this session.
func hostApp() -> String {
    let env = ProcessInfo.processInfo.environment
    if env["TERM_PROGRAM"] == "vscode" || env["VSCODE_PID"] != nil
        || (env["CLAUDE_CODE_ENTRYPOINT"] ?? "").contains("vscode") { return "VS Code" }
    var pid = getppid()
    for _ in 0..<12 where pid > 1 {
        var buf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            let path = String(cString: buf)
            if path.contains("/Claude.app/") || path.contains("Application Support/Claude/claude-code") { return "Desktop" }
            if path.contains("Visual Studio Code") || path.contains("Cursor.app") { return "VS Code" }
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
        pid = pid_t(info.pbi_ppid)
    }
    return "CLI"
}

let env = ProcessInfo.processInfo.environment
let message: [String: Any] = [
    "v": 1,
    "host": hostApp(),
    "term_program": env["TERM_PROGRAM"] ?? "",
    "event": event,
]
guard var line = try? JSONSerialization.data(withJSONObject: message) else { exit(0) }
line.append(0x0A)
let sent = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
guard sent == line.count, isPermission else { close(fd); exit(0) }

// MARK: - Wait for the notch's answer (PermissionRequest only)

// CLAUDE_NOTCH_WAIT, else the app's setting (~/.claude-notch/config.json), else 30 s.
let configured = (try? Data(contentsOf: URL(fileURLWithPath: NSHomeDirectory() + "/.claude-notch/config.json")))
    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["wait"] as? Int
// A wait of 0 would block forever, and Claude Code stops the hook after 60 s.
let wait = min(max(Int(env["CLAUDE_NOTCH_WAIT"] ?? "") ?? configured ?? 30, 1), 55)
var timeout = timeval(tv_sec: wait, tv_usec: 0)
setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

var reply = Data()
var chunk = [UInt8](repeating: 0, count: 512)
while !reply.contains(0x0A) {
    let n = read(fd, &chunk, chunk.count)
    if n <= 0 { break } // timeout, or the app closed the card: fall back to Claude Code's own prompt
    reply.append(contentsOf: chunk[0..<n])
}
close(fd)

guard let answer = (try? JSONSerialization.jsonObject(with: reply.prefix { $0 != 0x0A })) as? [String: Any],
      let behavior = answer["behavior"] as? String, behavior == "allow" || behavior == "deny" else { exit(0) }

var decision: [String: Any] = ["behavior": behavior]
if behavior == "deny" { decision["message"] = "Denied from ClaudeNotch." }
let output: [String: Any] = [
    "hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision],
]
if let data = try? JSONSerialization.data(withJSONObject: output) {
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}
exit(0)
