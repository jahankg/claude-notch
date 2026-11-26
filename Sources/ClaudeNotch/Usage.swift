import Foundation

/// Plan limits as the Claude app shows them, e.g. "5-hour limit · 93% · Resets Tue 12:20 AM".
///
/// Read passively during the normal Accessibility scan, from two places that are in
/// the tree whenever a chat is open (no window is opened or focused to get them):
/// - the composer's usage button: "Usage: 93% of 5-hour limit, Resets Tue 12:20 AM, …"
/// - the Usage popover's text, which also lists the weekly limit.
struct AppUsage: Equatable, Codable {
    struct Limit: Equatable, Codable {
        var name: String
        var percent: Int
        var resets: String?
        /// When we read it, to tell whether its reset time has since passed.
        var seenAt: Date? = nil

        static func == (a: Limit, b: Limit) -> Bool {
            a.name == b.name && a.percent == b.percent && a.resets == b.resets
        }

        /// "Tue 12:20 AM" / "Tue, Dec 1, 12:20 AM" → the first such moment after we read it.
        var resetDate: Date? {
            guard let resets, let seenAt else { return nil }
            let parts = resets.replacingOccurrences(of: ",", with: "").split(separator: " ")
            guard parts.count >= 3 else { return nil }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "EEE h:mm a"
            let short = [parts[0], parts[parts.count - 2], parts[parts.count - 1]].joined(separator: " ")
            guard let d = f.date(from: short) else { return nil }
            let cal = Calendar.current
            var comps = cal.dateComponents([.weekday, .hour, .minute], from: d)
            comps.second = 0
            return cal.nextDate(after: seenAt, matching: comps, matchingPolicy: .nextTime)
        }

        var hasReset: Bool { resetDate.map { $0 < Date() } ?? false }
    }

    var limits: [Limit]
    var readAt: Date

    static func parse(button: String?, dialogTexts: [String]) -> AppUsage? {
        var limits: [Limit] = []

        // Popover: "5-hour limit", "Resets Tue 12:20 AM", "93%", "Weekly · all models", "Resets Sun 4:00 AM", "31%"
        var current: Limit?
        for raw in dialogTexts {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if isLimitName(t) {
                if let c = current, c.percent >= 0 { limits.append(c) }
                current = Limit(name: t, percent: -1, resets: nil)
            } else if t.hasPrefix("Resets "), current != nil, current?.resets == nil {
                current?.resets = String(t.dropFirst("Resets ".count))
            } else if let p = percent(t), current != nil, current!.percent < 0 {
                current?.percent = p
            }
        }
        if let c = current, c.percent >= 0 { limits.append(c) }

        // Composer button: just the limit that matters most right now, but it's there whenever
        // a chat is open. Two wordings seen:
        //   "Usage: 93% of 5-hour limit, Resets Tue 12:20 AM, Compacts automatically"
        //   "Usage: Weekly · all models: 32%, Resets Sun 4:00 AM, Compacts automatically"
        if let button, let limit = parseButton(button), !limits.contains(where: { $0.name == limit.name }) {
            limits.append(limit)
        }
        let now = Date()
        for i in limits.indices { limits[i].seenAt = now }
        return limits.isEmpty ? nil : AppUsage(limits: limits, readAt: now)
    }

    static func parseButton(_ button: String) -> Limit? {
        let parts = button.dropFirst("Usage: ".count).components(separatedBy: ", ")
        guard let first = parts.first else { return nil }
        let resets = parts.first { $0.hasPrefix("Resets ") }.map { String($0.dropFirst("Resets ".count)) }
        if let r = first.range(of: "% of "), let pct = Int(first[..<r.lowerBound]) {
            return Limit(name: String(first[r.upperBound...]), percent: pct, resets: resets)
        }
        if let r = first.range(of: ": ", options: .backwards), first.hasSuffix("%"),
           let pct = Int(first[r.upperBound...].dropLast()) {
            return Limit(name: String(first[..<r.lowerBound]), percent: pct, resets: resets)
        }
        return nil
    }

    /// New readings replace old ones by name; limits we didn't see this time are kept
    /// until their reset time passes (the composer only names one limit at a time).
    func merged(into old: AppUsage?) -> AppUsage {
        var result = self
        for limit in old?.limits ?? [] where !limits.contains(where: { $0.name == limit.name }) && !limit.hasReset {
            result.limits.append(limit)
        }
        // Shortest window first: "5-hour" above "Weekly".
        result.limits.sort { ($0.name.hasPrefix("Weekly") ? 1 : 0) < ($1.name.hasPrefix("Weekly") ? 1 : 0) }
        return result
    }

    /// Drops limits whose reset time has passed.
    var current: AppUsage? {
        let kept = limits.filter { !$0.hasReset }
        return kept.isEmpty ? nil : AppUsage(limits: kept, readAt: readAt)
    }

    private static func isLimitName(_ t: String) -> Bool {
        guard !t.contains("%"), t.count < 40 else { return false }
        return t.hasSuffix(" limit") || t.hasPrefix("Weekly")
    }

    private static func percent(_ t: String) -> Int? {
        guard t.hasSuffix("%") else { return nil }
        return Int(t.dropLast())
    }

    /// Short display name: "5-hour limit" → "5-hour", "Weekly · all models" → "Weekly".
    static func shortName(_ name: String) -> String {
        var n = name
        if n.hasSuffix(" limit") { n = String(n.dropLast(" limit".count)) }
        if let dot = n.range(of: " · ") {
            let rest = n[dot.upperBound...]
            n = rest == "all models" ? String(n[..<dot.lowerBound]) : String(n[..<dot.lowerBound]) + " " + rest
        }
        return n
    }
}

/// Claude Code token totals from its local transcripts (~/.claude/projects/**/*.jsonl).
struct CodeUsage: Equatable {
    var todayInput = 0
    var todayOutput = 0
    var today: Int { todayInput + todayOutput }

    static func format(_ n: Int) -> String {
        switch n {
        case 1_000_000...: return String(format: "%.1fM", Double(n) / 1_000_000)
        case 1_000...: return String(format: "%.0fK", Double(n) / 1_000)
        default: return "\(n)"
        }
    }
}

/// Reads Claude Code transcripts incrementally: each file is read from where we
/// stopped last time, and each API message is counted once (a message is logged
/// once per content block, all with the same id and usage).
final class CodeUsageReader {
    private struct Entry { var at: Date; var input: Int; var output: Int }

    private let root: URL
    private var offsets: [String: UInt64] = [:]
    private var entries: [String: Entry] = [:]
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(root: URL = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects")) {
        self.root = root
    }

    /// Call off the main thread.
    func refresh(now: Date = Date()) -> CodeUsage {
        let cutoff = now.addingTimeInterval(-48 * 3600)
        if let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for case let url as URL in files where url.pathExtension == "jsonl" {
                // Files untouched for two days can't hold anything from today.
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < cutoff, offsets[url.path] == nil { continue }
                read(url)
            }
        }
        entries = entries.filter { $0.value.at > cutoff }

        let startOfDay = Calendar.current.startOfDay(for: now)
        var u = CodeUsage()
        for e in entries.values {
            if e.at >= startOfDay { u.todayInput += e.input; u.todayOutput += e.output }
        }
        return u
    }

    private func read(_ url: URL) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var start = offsets[url.path] ?? 0
        if start > size { start = 0 } // file was replaced
        guard size > start else { return }
        try? h.seek(toOffset: start)
        guard let data = try? h.readToEnd() else { return }
        // Only complete lines; a half-written last line is read next time.
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return }
        offsets[url.path] = start + UInt64(lastNewline - data.startIndex + 1)
        let needle = Data("\"usage\"".utf8)
        for line in data[data.startIndex...lastNewline].split(separator: 0x0A) where line.range(of: needle) != nil {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any],
                  let ts = obj["timestamp"] as? String, let at = iso.date(from: ts) else { continue }
            let id = msg["id"] as? String ?? (obj["uuid"] as? String ?? UUID().uuidString)
            let n = { (k: String) in usage[k] as? Int ?? 0 }
            let input = n("input_tokens") + n("cache_creation_input_tokens") + n("cache_read_input_tokens")
            entries[id] = Entry(at: at, input: input, output: n("output_tokens"))
        }
    }
}

/// Everything the usage view shows.
struct UsageSnapshot: Equatable {
    var app: AppUsage?
    var code: CodeUsage?
    var isEmpty: Bool { app == nil && (code?.today ?? 0) == 0 }
}

/// Keeps the usage numbers current: app limits come from the desktop scanner,
/// Claude Code tokens are re-read at most once a minute, and only while the usage
/// view is turned on.
@MainActor
final class UsageStore {
    private(set) var snapshot = UsageSnapshot()
    var onChange: (UsageSnapshot) -> Void = { _ in }

    private let reader = CodeUsageReader()
    private let queue = DispatchQueue(label: "claude-notch.usage", qos: .utility)
    private var timer: Timer?
    private var reading = false

    init() {
        // The last numbers we saw survive a restart (they're just percentages).
        if let data = UserDefaults.standard.data(forKey: "lastAppUsage"),
           let app = try? JSONDecoder().decode(AppUsage.self, from: data) {
            snapshot.app = app.current
        }
    }

    private var enabled = false

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        timer?.invalidate()
        timer = nil
        guard on else { return }
        refreshCode()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCode() }
        }
    }

    func updateApp(_ reading: AppUsage) {
        let usage = reading.merged(into: snapshot.app?.current)
        guard usage.limits != snapshot.app?.limits else { return }
        snapshot.app = usage
        if debugLogging { log("usage: \(usage.limits.map { "\($0.name) \($0.percent)% resets \($0.resets ?? "?")" })") }
        if let data = try? JSONEncoder().encode(usage) { UserDefaults.standard.set(data, forKey: "lastAppUsage") }
        onChange(snapshot)
    }

    private func refreshCode() {
        guard !reading else { return }
        reading = true
        let reader = self.reader
        queue.async { [weak self] in
            let code = reader.refresh()
            Task { @MainActor in
                guard let self else { return }
                self.reading = false
                let app = self.snapshot.app?.current // forget limits that have reset
                guard code != self.snapshot.code || app?.limits != self.snapshot.app?.limits else { return }
                self.snapshot.code = code
                self.snapshot.app = app
                if debugLogging { log("code usage today: \(code.todayInput) in, \(code.todayOutput) out") }
                self.onChange(self.snapshot)
            }
        }
    }
}
