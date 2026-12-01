import AppKit
import ApplicationServices

/// Watches the Claude desktop app (Chat, projects, Code tab) through the
/// Accessibility API and reports active sessions to the hub.
///
/// It re-reads the app's tree when Claude says something changed (AXObserver),
/// debounced, plus a slow safety poll. Reading happens off the main thread.
@MainActor
final class ClaudeDesktopSource {
    static let sourceName = "desktop"
    private static let bundleIDs = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]

    private let hub: ActivityHub
    private let queue = DispatchQueue(label: "claude-notch.desktop-ax", qos: .userInitiated)

    private var app: NSRunningApplication?
    private var appElement: AXUIElement?
    private var observer: AXObserver?
    private var pollTimer: Timer?
    private var scanScheduled = false
    private var scanning = false
    private var lastScanAt = Date.distantPast
    /// Window ids found by WindowFinder (only touched on `queue`).
    private nonisolated(unsafe) var offSpaceIDs: [UInt64] = []
    private nonisolated(unsafe) var lastDiscovery = Date.distantPast

    /// Sessions we believe are active, by name. Kept while out of sight (another
    /// tab, window closed) so switching views never counts as "finished".
    private var tracked: [String: Tracked] = [:]
    private var lastPrompt: PermissionPrompt?

    private struct Tracked {
        var name: String
        var status: ActiveSession.Status
        var startedAt: Date
        var lastSeen: Date
        var step: String?
        var progress: Double?
        var preview: String?
        var row: AXUIElement?
        /// When the row was first seen on screen without its "Running" label.
        var stoppedSince: Date?
        /// Pseudo-session for the open chat ("Stop" showing but no sidebar row).
        var isPage = false
        /// A project's summary row; hidden while a more specific session is active.
        var isProjectSummary = false
    }

    /// How long a chat must stay stopped before we call it done. Rows and the Stop
    /// button flicker during tool calls; a checkmark must never be taken back.
    private let doneDelay: TimeInterval = 1.5
    /// Drop sessions we haven't been able to see for this long.
    private let staleAfter: TimeInterval = 600

    /// True once macOS has granted Accessibility to this process.
    private(set) var isTrusted = AXIsProcessTrusted()
    var onTrustChange: (Bool) -> Void = { _ in }
    /// Plan usage, whenever a scan finds it.
    var onUsage: (AppUsage) -> Void = { _ in }

    init(hub: ActivityHub) {
        self.hub = hub
    }

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let launched = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                if let id = launched?.bundleIdentifier, Self.bundleIDs.contains(id) { self?.attach() }
            }
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let quit = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self, let quit, quit.processIdentifier == self.app?.processIdentifier else { return }
                self.detach()
                self.tracked.removeAll()
                self.publish()
            }
        }
        attach()
        // Safety net in case Claude stops sending notifications.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    // MARK: - Attaching to Claude

    private func attach() {
        isTrusted = AXIsProcessTrusted()
        onTrustChange(isTrusted)
        guard isTrusted else { return }
        guard let found = Self.bundleIDs.lazy
            .compactMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }).first
        else { return }
        if found.processIdentifier == app?.processIdentifier, observer != nil { return }
        detach()
        app = found
        let el = AXUIElementCreateApplication(found.processIdentifier)
        appElement = el
        // Electron/Chromium only builds the web-content tree for assistive clients that ask.
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        installObserver(pid: found.processIdentifier, element: el)
        if debugLogging { log("attached to Claude pid \(found.processIdentifier)") }
        requestScan()
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        appElement = nil
        app = nil
    }

    private func installObserver(pid: pid_t, element: AXUIElement) {
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let source = Unmanaged<ClaudeDesktopSource>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in source.requestScan() }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let names = [kAXCreatedNotification, kAXUIElementDestroyedNotification, kAXValueChangedNotification,
                     kAXTitleChangedNotification, kAXFocusedWindowChangedNotification,
                     kAXWindowCreatedNotification, kAXFocusedUIElementChangedNotification,
                     "AXLiveRegionChanged", "AXLayoutChanged", "AXLoadComplete"]
        for name in names { AXObserverAddNotification(obs, element, name as CFString, refcon) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
    }

    private func poll() {
        if !isTrusted || app == nil || app?.isTerminated == true { attach() }
        if appElement != nil, Date().timeIntervalSince(lastScanAt) > 1.8 { requestScan() }
    }

    // MARK: - Scanning

    /// Coalesces bursts of notifications (streaming text fires many) into one scan.
    func requestScan(after delay: TimeInterval = 0.15) {
        guard !scanScheduled else { return }
        scanScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { @MainActor in self?.runScan() }
        }
    }

    private func runScan() {
        scanScheduled = false
        guard let element = appElement, let pid = app?.processIdentifier, !scanning else { return }
        scanning = true
        queue.async { [weak self] in
            guard let self else { return }
            var scan = ClaudeScanner.scan(element)
            if !scan.hasWindow {
                // Not on this Space (or full screen elsewhere): reach the window by id.
                scan = ClaudeScanner.scan(element, offSpaceWindows: self.offSpaceWindows(pid: pid))
            }
            Task { @MainActor in
                self.scanning = false
                self.lastScanAt = Date()
                self.apply(scan)
            }
        }
    }

    /// Claude's windows on other Spaces. Ids are cached; rediscovered at most every 15 s
    /// when the cached ones stop working (window closed and reopened).
    private nonisolated func offSpaceWindows(pid: pid_t) -> [AXUIElement] {
        var windows = offSpaceIDs.compactMap { WindowFinder.element(pid: pid, id: $0) }
            .filter(WindowFinder.isStandardWindow)
        if windows.isEmpty, Date().timeIntervalSince(lastDiscovery) > 15 {
            lastDiscovery = Date()
            let started = Date()
            offSpaceIDs = WindowFinder.discover(pid: pid)
            windows = offSpaceIDs.compactMap { WindowFinder.element(pid: pid, id: $0) }
            if debugLogging {
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                Task { @MainActor in log("window discovery: \(windows.count) window(s) in \(ms)ms") }
            }
        }
        return windows
    }

    // MARK: - Turning scans into sessions

    private func apply(_ scan: ClaudeScan) {
        let now = Date()
        if debugLogging {
            log(String(format: "scan %.0fms %d nodes window=%@ stop=%@ sessions=%@ step=%@ prompt=%@",
                       scan.duration * 1000, scan.nodeCount, scan.hasWindow ? "y" : "n",
                       scan.hasStopButton ? "y" : "n",
                       scan.sessions.map { "\($0.name)[\($0.status)]" }.description,
                       scan.step ?? "-", scan.permission?.title ?? "-")
                + " page=\(scan.pageTitle)" + (scan.threadLabels.isEmpty ? "" : " threads=\(scan.threadLabels)"))
        }
        if let usage = scan.usage { onUsage(usage) }
        // No window open: nothing to read. Keep what we had (it may still be running).
        guard scan.hasWindow else { expireStale(now); publish(); return }

        let pageName = Self.pageName(scan.pageTitle)
        var seenNames = Set<String>()

        // 1. Sidebar rows that say Running / Needs attention.
        for s in scan.sessions {
            seenNames.insert(s.name)
            var t = tracked[s.name] ?? Tracked(name: s.name, status: s.status == .running ? .running : .needsYou,
                                               startedAt: now, lastSeen: now)
            t.status = s.status == .running ? .running : .needsYou
            t.lastSeen = now
            t.row = s.row
            t.stoppedSince = nil
            t.isProjectSummary = s.isProjectSummary
            tracked[s.name] = t
        }

        // 2. The open chat: "Stop" with no running sidebar row at all (sidebar hidden, or a
        //    brand-new chat). If any row says Running, the Stop button belongs to it.
        // Longest match wins, so "Notes" doesn't claim the page of "Notes on the notch".
        let openChat = tracked.keys.filter { !$0.isEmpty && pageName.hasPrefix($0) }.max { $0.count < $1.count }
        let sidebarRunning = scan.sessions.contains { $0.status == .running && !$0.isProjectSummary }
        if scan.hasStopButton, openChat == nil, !sidebarRunning, !pageName.isEmpty {
            seenNames.insert(pageName)
            var t = tracked[pageName] ?? Tracked(name: pageName, status: .running, startedAt: now, lastSeen: now, isPage: true)
            t.status = .running
            t.lastSeen = now
            t.stoppedSince = nil
            tracked[pageName] = t
        }
        let current = openChat ?? (tracked[pageName] != nil ? pageName : nil)

        // 3. Step text, "Asking a question" and prompts belong to the open chat.
        if let current {
            tracked[current]?.step = scan.step
            tracked[current]?.progress = scan.progress
            tracked[current]?.preview = scan.lastReply
            if scan.isAskingQuestion { tracked[current]?.status = .needsYou }
        }
        let prompt = scan.permission
        lastPrompt = prompt

        // 4. Sessions no longer marked active.
        for (name, t) in tracked where !seenNames.contains(name) {
            // The open-chat stand-in only means something while that chat is open.
            if t.isPage && pageName != name { tracked[name] = nil; continue }
            let visible = t.isPage ? (pageName == name) : scan.canSee(name)
            // If this chat is open and its Stop button is still showing, it isn't finished.
            let stillStopping = scan.hasStopButton && (t.isPage || pageName.hasPrefix(name))
            if stillStopping {
                tracked[name]?.stoppedSince = nil
                tracked[name]?.lastSeen = now
            } else if visible {
                // Its row is on screen without "Running": finished (after a short settle).
                let since = t.stoppedSince ?? now
                if now.timeIntervalSince(since) >= doneDelay {
                    tracked[name] = nil
                    if t.status == .running { hub.finished(name: name) }
                } else {
                    tracked[name]?.stoppedSince = since
                    requestScan(after: doneDelay + 0.1)
                }
            }
            // Not visible (other tab, sidebar collapsed): keep it until we can see it again.
        }
        expireStale(now)

        // A prompt with no tracked chat (e.g. a folder prompt in a brand-new chat).
        if prompt != nil, current == nil, tracked[pageName] == nil, !pageName.isEmpty {
            tracked[pageName] = Tracked(name: pageName, status: .running, startedAt: now, lastSeen: now, isPage: true)
        }
        publish(promptOwner: prompt != nil ? (current ?? pageName) : nil)
    }

    private func expireStale(_ now: Date) {
        tracked = tracked.filter { now.timeIntervalSince($0.value.lastSeen) < staleAfter }
    }

    private func publish(promptOwner: String? = nil) {
        // "Project, Running" says the same thing as its working thread; show the thread.
        let hasSpecific = tracked.values.contains { !$0.isProjectSummary }
        let visible = tracked.values.filter { !$0.isProjectSummary || !hasSpecific || $0.name == promptOwner }
        let sessions: [ActiveSession] = visible.map { t in
            var s = ActiveSession(id: "desktop:\(t.name)", name: t.name, source: "Claude",
                                  status: t.status, step: t.step, startedAt: t.startedAt)
            s.progress = t.progress
            s.preview = t.preview
            if t.name == promptOwner, let p = lastPrompt {
                s.status = .permission
                s.permission = .init(title: p.title, detail: p.detail) { [weak self] allow in
                    self?.press(allow ? p.allow : p.deny, label: allow ? p.allowLabel : p.denyLabel)
                }
            }
            let row = t.row
            s.open = { [weak self] in self?.open(row: row) }
            return s
        }
        hub.update(source: Self.sourceName, sessions: sessions)
    }

    // MARK: - Acting on Claude

    /// Presses a button in Claude without bringing it to the front.
    private func press(_ button: AXUIElement, label: String) {
        queue.async { [weak self] in
            let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
            Task { @MainActor in
                if debugLogging { log("pressed \"\(label)\": \(result == .success ? "ok" : "AXError \(result.rawValue)")") }
                if result != .success { self?.lastPrompt = nil; self?.publish() }
                self?.requestScan(after: 0.2)
            }
        }
    }

    /// Brings Claude forward and opens the chat by pressing its sidebar row.
    private func open(row: AXUIElement?) {
        app?.activate()
        guard let row else { return }
        queue.async { _ = AXUIElementPerformAction(row, kAXPressAction as CFString) }
    }

    /// "Greeting - Claude" → "Greeting".
    private static func pageName(_ title: String) -> String {
        for suffix in [" - Claude Code", " - Claude", " — Claude"] where title.hasSuffix(suffix) {
            return String(title.dropLast(suffix.count))
        }
        return title
    }
}
