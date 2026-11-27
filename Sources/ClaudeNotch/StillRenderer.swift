import AppKit
import SwiftUI

/// Renders each state to a PNG with ImageRenderer. Useful for docs and for
/// checking the layout on machines where screen capture isn't allowed.
@MainActor
enum StillRenderer {
    static func renderAll(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let started = Date().addingTimeInterval(-7)
        let sampleUsage = UsageSnapshot(
            app: AppUsage(limits: [.init(name: "5-hour limit", percent: 93, resets: "Tue 12:20 AM"),
                                   .init(name: "Weekly · all models", percent: 31, resets: "Sun 4:00 AM")],
                          readAt: Date()),
            code: CodeUsage(todayInput: 2_310_000, todayOutput: 48_000))
        let pill = NotchGeometry(hasNotch: false, notchWidth: 0, notchHeight: NotchMetrics.pillHeight,
                                 centerX: 0, top: 0)
        let cases: [(String, NotchState, Bool)] = [
            ("1-idle", .idle, false),
            ("2-working-spinner", .working(step: "Thinking…", progress: nil, startedAt: started), false),
            ("3-working-progress", .working(step: "Using Google Calendar…", progress: 0.6, startedAt: started), false),
            ("4-working-hover", .working(step: "Using Google Calendar…", progress: 0.6, startedAt: started), true),
            ("5-done", .done, false),
            ("6-permission", .permission(title: "Claude wants to access a folder",
                                         detail: "~/Downloads"), false),
            ("7-usage-hover", .idle, true),
            ("8-working-preview", .working(step: "Editing NotchView.swift…", progress: 0.4, startedAt: started), true),
            ("9-pill-working", .working(step: "Thinking…", progress: 0.4, startedAt: started), false),
            ("10-pill-done", .done, false),
        ]
        renderSettings(to: dir.appendingPathComponent("settings.png"))
        for (name, state, hover) in cases {
            let model = NotchModel()
            model.animationsEnabled = false
            model.set(state)
            model.isHovering = hover
            model.usage = sampleUsage
            if name.contains("preview") {
                model.previewEnabled = true
                var s = ActiveSession(id: "x", name: "claude-notch", source: "Code · CLI", status: .running,
                                      startedAt: started)
                s.preview = "Done. The usage view now reads your plan limits without opening Settings."
                model.set(state, sessions: [SessionSummary(s)])
            }
            if name.contains("pill") { model.geometry = pill }
            let topStrip: CGFloat = name.contains("pill") ? 24 : model.geometry.notchHeight
            let pad: CGFloat = name.contains("pill") ? 30 : 0

            // Grey backdrop with a lighter strip standing in for the menu bar.
            let view = ZStack(alignment: .top) {
                Color(white: 0.82)
                Color(white: 0.92).frame(height: topStrip)
                NotchView(model: model).padding(.top, pad)
            }
            .frame(width: NotchMetrics.canvas.width, height: 200)

            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.nsImage,
                  let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                print("✗ could not render \(name)")
                continue
            }
            let url = dir.appendingPathComponent("\(name).png")
            try? png.write(to: url)
            print("✓ \(url.path)")
        }
    }

    /// The Settings window, drawn offscreen (AppKit controls don't go through ImageRenderer).
    static func renderSettings(to url: URL) {
        let host = NSHostingView(rootView: SettingsView(settings: .shared, hooksInstalled: { false }, toggleHooks: {}))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("✓ \(url.path)")
    }
}
