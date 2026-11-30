import AppKit
import SwiftUI

/// Borderless, transparent panel that floats above the menu bar on every space
/// and never takes focus away from the app you're using.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        // Above the menu bar so the island can cover the notch area.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    // Never takes keyboard focus: whatever you're typing in keeps receiving it.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Allow sitting over the menu bar / notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Hosting view that takes the first click, so buttons work even though the
/// panel is never the key window.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the panel, keeps it pinned over the notch, and turns mouse handling
/// on only while the pointer is over the black island.
@MainActor
final class NotchWindowController {
    let model: NotchModel
    let panel: NotchPanel
    private var mouseTimer: Timer?
    private var spaceLock: SpaceLock?

    init(model: NotchModel) {
        self.model = model
        panel = NotchPanel(contentRect: .zero)
        let host = FirstClickHostingView(rootView: NotchView(model: model))
        panel.contentView = host
        reposition()
        panel.orderFrontRegardless()
        // Pin it in its own Space so swiping between Spaces / Mission Control never moves it.
        if let lock = SpaceLock(), lock.attach(panel) {
            spaceLock = lock
            if debugLogging { log("panel locked in space \(lock.spaceID)") }
        } else if debugLogging {
            log("space lock unavailable; using collection behaviour only")
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reposition() }
        }
        // "The display I'm using": follow the frontmost app to its display.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard AppSettings.shared.display == "active" else { return }
                // NSScreen.main updates a moment after activation.
                try? await Task.sleep(nanoseconds: 150_000_000)
                self?.reposition()
            }
        }
        // Poll the pointer instead of using tracking areas: the panel ignores the
        // mouse most of the time, so it can't receive enter/exit events itself.
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.trackMouse() }
        }
    }

    /// Place the fixed-size canvas so its top centre sits on the notch.
    func reposition() {
        let g = NotchGeometry.current(display: AppSettings.shared.display)
        if g != model.geometry { model.geometry = g }
        let c = NotchMetrics.canvas
        panel.setFrame(NSRect(x: g.centerX - c.width / 2, y: g.top - c.height,
                              width: c.width, height: c.height), display: true)
    }

    /// The island's rectangle in screen coordinates.
    private var islandRect: NSRect {
        let g = model.geometry
        let s = model.islandSize
        return NSRect(x: g.centerX - s.width / 2, y: g.top - s.height, width: s.width, height: s.height)
    }

    private func trackMouse() {
        guard model.isVisible else {
            panel.ignoresMouseEvents = true
            model.setHovering(false)
            return
        }
        let inside = islandRect.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
        panel.ignoresMouseEvents = !inside
        let changed = inside != model.isHovering
        model.setHovering(inside)
        if changed, debugLogging {
            let size = model.islandSize
            log("hover \(inside ? "on" : "off"): island \(Int(size.width))×\(Int(size.height))\(model.showsUsage ? " (usage view, \(model.usageRows) rows)" : "")")
        }
    }
}
