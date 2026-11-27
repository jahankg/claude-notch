import AppKit
import SwiftUI

/// What the notch is currently showing. `ActivityHub` picks it from all the
/// active sessions; `NotchModel.sessions` holds the full list for hover.
enum NotchState: Equatable {
    /// Nothing to show: the island is the same size and colour as the notch.
    case idle
    /// Claude is working. `progress` is 0...1, or nil when we can't tell (spinner).
    case working(step: String, progress: Double?, startedAt: Date)
    /// Claude finished. Shows the checkmark; the hub moves on after ~2.3 s.
    case done
    /// Claude is waiting for the user to approve something.
    case permission(title: String, detail: String)
    /// A conversation is waiting on you (a question, or "needs attention").
    case needsYou(String)
}

extension Animation {
    /// The one spring used for every size change, so the island moves as a single object.
    static let notch = Animation.spring(response: 0.35, dampingFraction: 0.8)
}

/// Where the island lives. On a display with a notch it hangs from the notch;
/// anywhere else (Macs without a notch, external displays) it's a floating pill
/// just below the menu bar.
struct NotchGeometry: Equatable {
    var hasNotch: Bool
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var centerX: CGFloat
    /// Top edge of the island in screen coordinates.
    var top: CGFloat

    var isPill: Bool { !hasNotch }

    /// `display`: "notch" = the built-in notch display if there is one, else the menu-bar display;
    /// "active" = the display you're working on (the one with the key window).
    static func current(display: String = "notch") -> NotchGeometry {
        let screens = NSScreen.screens
        let notched = screens.first { $0.safeAreaInsets.top > 0 }
        let target: NSScreen? = display == "active" ? (NSScreen.main ?? notched) : (notched ?? screens.first)
        if let s = target, s.safeAreaInsets.top > 0 {
            var width: CGFloat = 200
            var center = s.frame.midX
            // The areas left and right of the camera housing; the gap between them is the notch.
            if let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea {
                width = s.frame.width - left.width - right.width
                center = s.frame.minX + left.width + width / 2
            }
            return NotchGeometry(hasNotch: true, notchWidth: width, notchHeight: s.safeAreaInsets.top,
                                 centerX: center, top: s.frame.maxY)
        }
        // No notch here: a pill floating just under the menu bar.
        let s = target ?? NSScreen.main ?? screens.first
        let frame = s?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let menuBarBottom = min(s?.visibleFrame.maxY ?? frame.maxY, frame.maxY - NSStatusBar.system.thickness)
        return NotchGeometry(hasNotch: false, notchWidth: 0, notchHeight: NotchMetrics.pillHeight,
                             centerX: frame.midX, top: menuBarBottom - 6)
    }
}

/// Size constants for the island.
enum NotchMetrics {
    /// Width of each "wing" that pokes out beside the notch while working.
    static let wing: CGFloat = 44
    /// Gap between a wing's content and the island's outer edge (same on both sides).
    static let wingInset: CGFloat = 12
    /// Extra height when hovering shows the step text.
    static let hoverExtra: CGFloat = 26
    /// Height of each extra row when hover lists several sessions.
    static let hoverRow: CGFloat = 20
    static let maxHoverRows = 4
    /// Height of the floating pill used where there's no notch.
    static let pillHeight: CGFloat = 28
    /// Height of one line in the usage view.
    static let usageRow: CGFloat = 20
    /// Extra height of the permission card below the notch.
    static let permissionExtra: CGFloat = 98
    static let permissionWidth: CGFloat = 360
    /// The panel is a fixed transparent canvas; the island is drawn inside it.
    static let canvas = CGSize(width: 640, height: 260)
}

/// Single source of truth for the island. `ActivityHub` (or the demo) calls
/// `set(_:sessions:)`; the view just renders it.
@MainActor
final class NotchModel: ObservableObject {
    @Published private(set) var state: NotchState = .idle
    @Published var isHovering = false
    /// Every active session, most urgent first (for the hover list and count badge).
    @Published var sessions: [SessionSummary] = []
    @Published var geometry = NotchGeometry.current()
    /// Plan limits and Claude Code tokens for the usage view.
    @Published var usage = UsageSnapshot()
    /// Mirrors of the settings the view needs.
    @Published var usageEnabled = true
    @Published var previewEnabled = false
    /// Turned off when rendering still images, so badges appear fully drawn.
    var animationsEnabled = true

    /// Called by the permission card's buttons (and ⌃⌥A / ⌃⌥D).
    var onAllow: () -> Void = {}
    var onDeny: () -> Void = {}
    /// Tapping the island (outside the buttons): open the conversation.
    var onTap: () -> Void = {}

    func set(_ newState: NotchState, sessions: [SessionSummary]? = nil) {
        guard newState != state || (sessions != nil && sessions != self.sessions) else { return }
        let apply = {
            self.state = newState
            if let sessions { self.sessions = sessions }
        }
        if animationsEnabled { withAnimation(.notch, apply) } else { apply() }
    }

    /// Sessions doing something, for the count badge.
    var activeCount: Int { sessions.count }

    /// Rows the hover list shows (only when there's more than one session).
    var hoverRows: [SessionSummary] {
        sessions.count > 1 ? Array(sessions.prefix(NotchMetrics.maxHoverRows)) : []
    }

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        withAnimation(.notch) { isHovering = hovering }
    }

    /// Hover expands the island while Claude is working or waiting on you.
    var showsStepText: Bool {
        switch state {
        case .working, .needsYou: return isHovering
        default: return false
        }
    }

    /// Hovering the idle notch shows usage (when turned on and we have numbers).
    var showsUsage: Bool {
        state == .idle && isHovering && usageEnabled && !usage.isEmpty && geometry.hasNotch
    }

    /// Lines in the usage view: one per plan limit plus one for Claude Code.
    var usageRows: Int {
        (usage.app?.limits.count ?? 0) + ((usage.code?.today ?? 0) > 0 ? 1 : 0)
    }

    /// The preview line under the step (single session, setting on, something to show).
    var previewLine: String? {
        guard previewEnabled, hoverRows.isEmpty, let p = sessions.first?.preview, !p.isEmpty else { return nil }
        return p
    }

    /// Whether anything should be drawn at all (on a notch Mac, idle blends in; elsewhere it hides).
    var isVisible: Bool {
        state != .idle || geometry.hasNotch
    }

    /// Size of the black island, not counting the small outward flare at the top corners.
    var islandSize: CGSize {
        let g = geometry
        let base = g.notchWidth
        let h = g.notchHeight
        switch state {
        case .idle:
            guard showsUsage else { return CGSize(width: base, height: h) }
            return CGSize(width: max(base + NotchMetrics.wing * 2, 320),
                          height: h + CGFloat(usageRows) * NotchMetrics.usageRow + 14)
        case .working, .needsYou:
            let w = base + NotchMetrics.wing * 2
            guard showsStepText else { return CGSize(width: w, height: h) }
            var rows = CGFloat(max(hoverRows.count, 1))
            if previewLine != nil { rows += 1 }
            return CGSize(width: max(w, 320),
                          height: h + NotchMetrics.hoverExtra + (rows - 1) * NotchMetrics.hoverRow)
        case .done:
            return CGSize(width: base + NotchMetrics.wing * 2, height: h)
        case .permission:
            return CGSize(width: max(base + NotchMetrics.wing * 2, NotchMetrics.permissionWidth),
                          height: h + NotchMetrics.permissionExtra)
        }
    }

    /// Corner radii: (outward flare at the top, rounding at the bottom).
    var radii: (top: CGFloat, bottom: CGFloat) {
        if geometry.isPill {
            if case .permission = state { return (0, 28) }
            return (0, min(islandSize.height / 2, 18))
        }
        switch state {
        case .idle: return showsUsage ? (8, 16) : (6, 8)
        case .working, .done, .needsYou: return showsStepText ? (8, 16) : (6, 12)
        case .permission: return (10, 28)
        }
    }
}
