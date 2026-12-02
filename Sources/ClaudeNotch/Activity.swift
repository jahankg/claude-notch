import Foundation

/// One Claude conversation that's doing something, from any source
/// (the Claude desktop app, or Claude Code through hooks).
struct ActiveSession: Identifiable {
    enum Status: Int, Comparable {
        case running = 1, needsYou = 2, permission = 3
        static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
    }

    struct Permission {
        var title: String
        var detail: String
        /// Answers the prompt in its source; `true` = allow.
        var respond: (Bool) -> Void
    }

    /// Stable key, e.g. "desktop:Greeting" or "code:<session id>".
    let id: String
    var name: String
    /// Where it runs, shown in the hover list ("Claude", "Code · CLI", …).
    var source: String
    var status: Status
    var step: String?
    /// 0...1 when the session shows a checklist ("Step 2 of 5", Claude Code's todo list).
    var progress: Double?
    /// Start of Claude's latest reply, for the optional hover preview.
    var preview: String?
    var startedAt: Date
    var permission: Permission?
    /// Brings this conversation to the front.
    var open: (() -> Void)?
}

/// Merges sessions from every source and decides what the notch shows.
///
/// Priority: a permission prompt, then anything running, then "needs you".
/// When a session finishes, the checkmark plays for a moment (2.3 s by default) (unless a prompt
/// is waiting) before the notch goes back to whatever is still active.
@MainActor
final class ActivityHub {
    /// Sessions keyed by source name, so each source replaces only its own.
    private var bySource: [String: [ActiveSession]] = [:]
    private var doneUntil: Date?
    private var doneTask: Task<Void, Never>?

    /// How long the checkmark stays (Settings).
    var holdTime: () -> TimeInterval = { 2.3 }
    /// True while a Focus should keep the notch quiet.
    var isQuiet: () -> Bool = { false }
    /// A session finished (for the optional sound).
    var onFinished: (String) -> Void = { _ in }

    /// Called whenever the notch should change.
    var onChange: (NotchState, [SessionSummary]) -> Void = { _, _ in }

    var sessions: [ActiveSession] {
        bySource.values.flatMap { $0 }
            .sorted { ($0.status, $1.startedAt) > ($1.status, $0.startedAt) }
    }

    func update(source: String, sessions: [ActiveSession]) {
        bySource[source] = sessions
        publish()
    }

    /// A session finished normally: play the checkmark.
    func finished(name: String) {
        if debugLogging { log("done: \(name)") }
        onFinished(name)
        // Focus on: no checkmark (the notch just goes back to whatever is still active).
        guard !isQuiet() else { publish(); return }
        let hold = max(0.5, holdTime())
        doneUntil = Date().addingTimeInterval(hold)
        doneTask?.cancel()
        doneTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((hold + 0.05) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.doneUntil = nil
            self?.publish()
        }
        publish()
    }

    /// The notch's Allow / Deny (click or ⌃⌥A / ⌃⌥D).
    func respond(allow: Bool) {
        guard let s = sessions.first(where: { $0.status == .permission }), let p = s.permission else { return }
        p.respond(allow)
    }

    /// Tapping the notch: open the most urgent conversation.
    func openMostUrgent() {
        sessions.first?.open?()
    }

    private func publish() {
        let all = sessions
        let summaries = all.map(SessionSummary.init)
        let state: NotchState
        if let p = all.first(where: { $0.status == .permission }), let perm = p.permission {
            state = .permission(title: perm.title, detail: perm.detail)
        } else if let until = doneUntil, until > Date() {
            state = .done
        } else if let first = all.first(where: { $0.status == .running }) {
            let earliest = all.filter { $0.status == .running }.map(\.startedAt).min() ?? first.startedAt
            // A ring only means something for one chat; with several running it stays a spinner.
            let running = all.filter { $0.status == .running }
            let progress = running.count == 1 ? first.progress : nil
            state = .working(step: first.step ?? "Working…", progress: progress, startedAt: earliest)
        } else if let waiting = all.first(where: { $0.status == .needsYou }) {
            state = .needsYou(waiting.name)
        } else {
            state = .idle
        }
        onChange(state, summaries)
    }
}

/// What the hover list shows for one session.
struct SessionSummary: Equatable, Identifiable {
    let id: String
    var name: String
    var source: String
    var status: ActiveSession.Status
    var step: String?
    var preview: String?

    init(_ s: ActiveSession) {
        id = s.id; name = s.name; source = s.source; status = s.status; step = s.step; preview = s.preview
    }
}

/// Set by --debug. Only then is anything about your chats printed.
var debugLogging = false

func log(_ message: String) {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    print("[\(f.string(from: Date()))] \(message)")
    fflush(stdout)
}
