import SwiftUI

/// The black island outline: square top edge that flares outward into the menu
/// bar (like the real notch), with rounded bottom corners.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// No notch to hang from: a plain rounded pill.
    var pill = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        if pill { return Path(roundedRect: r, cornerRadius: min(bottomRadius, r.height / 2), style: .continuous) }
        let t = topRadius
        let b = min(bottomRadius, (r.height - t) , (r.width - 2 * t) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Everything drawn in the notch panel. Sits at the top centre of a fixed,
/// transparent canvas; only the black island is visible.
struct NotchView: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        let size = model.islandSize
        let r = model.radii
        let pill = model.geometry.isPill
        let shape = NotchShape(topRadius: r.top, bottomRadius: r.bottom, pill: pill)

        ZStack(alignment: .top) {
            shape.fill(Color.black)
            // A floating pill sits over other windows, so give it a faint edge.
            if pill { shape.stroke(Color.white.opacity(0.14), lineWidth: 1) }
            content
                .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: size.width + 2 * r.top, height: size.height)
        .clipShape(shape)
        .contentShape(shape)
        // Tapping the island opens the conversation (the permission card's buttons take their own taps).
        .onTapGesture { model.onTap() }
        .opacity(model.isVisible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Content per state

    @ViewBuilder private var content: some View {
        VStack(spacing: 0) {
            topRow.frame(height: model.geometry.notchHeight)
            switch model.state {
            case .idle:
                if model.showsUsage { UsageView(usage: model.usage).transition(.opacity) }
            case .working, .needsYou:
                if model.showsStepText { hoverDetail.transition(.opacity) }
            case .permission(let title, let detail):
                PermissionCard(title: title, detail: detail, onDeny: model.onDeny, onAllow: model.onAllow)
                    .transition(.scale(scale: 0.5, anchor: .top).combined(with: .opacity))
            default:
                EmptyView()
            }
        }
    }

    /// What hover reveals: the current step, or one row per session when several are active.
    @ViewBuilder private var hoverDetail: some View {
        if model.hoverRows.isEmpty {
            VStack(spacing: 0) {
                Text(hoverLine)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: NotchMetrics.hoverExtra - 6)
                if let preview = model.previewLine {
                    Text(preview)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: NotchMetrics.hoverRow)
                }
            }
            .padding(.horizontal, 16)
        } else {
            VStack(spacing: 0) {
                ForEach(model.hoverRows) { SessionRow(session: $0) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
        }
    }

    private var hoverLine: String {
        switch model.state {
        case .working(let step, _, _): return step
        case .needsYou(let name): return "\(name) is waiting for you"
        default: return ""
        }
    }

    /// The row level with the notch: one wing on each side of the camera housing.
    private var topRow: some View {
        HStack(spacing: 0) {
            leftWing
                .frame(width: NotchMetrics.wing - NotchMetrics.wingInset, alignment: .leading)
                .padding(.leading, NotchMetrics.wingInset)
            Spacer(minLength: model.geometry.notchWidth)
            rightWing
                .frame(width: NotchMetrics.wing - NotchMetrics.wingInset, alignment: .trailing)
                .padding(.trailing, NotchMetrics.wingInset)
        }
    }

    @ViewBuilder private var leftWing: some View {
        switch model.state {
        case .working(_, let progress, _):
            ProgressRing(progress: progress)
                .frame(width: 16, height: 16)
                .overlay(alignment: .topTrailing) { countBadge }
                .transition(.opacity)
        case .needsYou:
            Circle()
                .fill(Color.orange)
                .frame(width: 8, height: 8)
                .frame(width: 16, height: 16)
                .overlay(alignment: .topTrailing) { countBadge }
                .transition(.opacity)
        case .done:
            CheckmarkBadge(animated: model.animationsEnabled)
                .frame(width: 16, height: 16)
                .transition(.opacity)
        case .idle, .permission:
            Color.clear
        }
    }

    @ViewBuilder private var rightWing: some View {
        switch model.state {
        case .working(_, _, let startedAt):
            ElapsedText(since: startedAt).transition(.opacity)
        case .needsYou:
            Image(systemName: "bubble.left.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.orange)
                .transition(.opacity)
        case .done:
            Text("Done")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(red: 0.2, green: 0.84, blue: 0.4))
                .transition(.opacity)
        default:
            Color.clear
        }
    }
}

extension NotchView {
    /// Small count when more than one session is active.
    @ViewBuilder var countBadge: some View {
        if model.activeCount > 1 {
            Text("\(model.activeCount)")
                .font(.system(size: 8, weight: .bold).monospacedDigit())
                .foregroundColor(.black)
                .frame(minWidth: 11, minHeight: 11)
                .background(Circle().fill(Color.white))
                .offset(x: 6, y: -5)
        }
    }
}

/// One line of the hover list: status dot, chat name, and what it's doing.
struct SessionRow: View {
    let session: SessionSummary

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(session.name)
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(session.step ?? status)
                .foregroundColor(.white.opacity(0.5))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 11, weight: .medium))
        .frame(height: NotchMetrics.hoverRow)
    }

    private var color: Color {
        switch session.status {
        case .permission, .needsYou: return .orange
        case .running: return .white
        }
    }

    private var status: String {
        switch session.status {
        case .permission: return "needs permission"
        case .needsYou: return "waiting for you"
        case .running: return session.source
        }
    }
}

/// "0:07"-style timer for the right wing.
struct ElapsedText: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let secs = max(0, Int(context.date.timeIntervalSince(since)))
            Text(String(format: "%d:%02d", secs / 60, secs % 60))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.7))
        }
    }
}

/// The card that grows out of the notch when Claude asks for permission,
/// laid out like an iOS Dynamic Island alert.
struct PermissionCard: View {
    let title: String
    let detail: String
    let onDeny: () -> Void
    let onAllow: () -> Void

    /// Claude's terracotta orange.
    static let claudeOrange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        VStack(spacing: 14) {
            // Row 1: icon, title, and the path being asked about.
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(Self.claudeOrange.opacity(0.18))
                    Image(systemName: "sparkle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Self.claudeOrange)
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10))
                        Text(Self.displayPath(detail))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.55))
                }
                Spacer(minLength: 0)
            }

            // Row 2: two equal-width capsules. ⌃⌥D = Deny, ⌃⌥A = Allow (see PermissionHotKeys).
            HStack(spacing: 8) {
                Button(action: onDeny) { Self.label("Deny", hint: "⌃⌥D") }
                    .buttonStyle(CapsuleButtonStyle(prominent: false))
                Button(action: onAllow) { Self.label("Allow", hint: "⌃⌥A") }
                    .buttonStyle(CapsuleButtonStyle(prominent: true))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Button title with its global shortcut in small, faded type.
    static func label(_ title: String, hint: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Text(hint)
                .font(.system(size: 10, weight: .medium))
                .opacity(0.45)
        }
        .frame(maxWidth: .infinity)
    }

    /// "/Users/you/Downloads" → "~/Downloads".
    static func displayPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

/// iOS-style capsule button, 32 pt tall: white for the main action, dark grey
/// for the other. Brightens slightly on hover and dips when pressed.
struct CapsuleButtonStyle: ButtonStyle {
    var prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        CapsuleButton(configuration: configuration, prominent: prominent)
    }

    private struct CapsuleButton: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(prominent ? .black : .white)
                .frame(height: 32)
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }

        private var fill: Color {
            let pressed = configuration.isPressed
            if prominent { return Color.white.opacity(pressed ? 0.75 : hovering ? 0.88 : 1) }
            return Color.white.opacity(pressed ? 0.10 : hovering ? 0.22 : 0.15)
        }
    }
}

/// The usage view: what hovering the idle notch shows when "Show usage" is on.
///   ◔ 5-hour    93%   resets Tue 12:20 AM
///   ◔ Weekly    31%   resets Sun 4:00 AM
///   ⌘ Claude Code today   2.4M tokens
struct UsageView: View {
    let usage: UsageSnapshot

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array((usage.app?.limits ?? []).enumerated()), id: \.offset) { _, limit in
                HStack(spacing: 8) {
                    ProgressRing(progress: Double(limit.percent) / 100, lineWidth: 2, color: Self.color(limit.percent))
                        .frame(width: 12, height: 12)
                    Text(AppUsage.shortName(limit.name))
                        .foregroundColor(.white.opacity(0.9))
                    Text("\(limit.percent)%")
                        .foregroundColor(Self.color(limit.percent))
                        .monospacedDigit()
                    Spacer(minLength: 4)
                    if let resets = limit.resets {
                        Text("resets \(resets)").foregroundColor(.white.opacity(0.45))
                    }
                }
                .frame(height: NotchMetrics.usageRow)
            }
            if let code = usage.code, code.today > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                        .frame(width: 12, height: 12)
                    Text("Claude Code today").foregroundColor(.white.opacity(0.9))
                    Spacer(minLength: 4)
                    Text("\(CodeUsage.format(code.today)) tokens")
                        .foregroundColor(.white.opacity(0.45))
                        .monospacedDigit()
                }
                .frame(height: NotchMetrics.usageRow)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 18)
        .padding(.top, 2)
    }

    /// White normally, amber from 75 %, red from 90 %.
    static func color(_ percent: Int) -> Color {
        switch percent {
        case 90...: return Color(red: 1, green: 0.42, blue: 0.38)
        case 75...: return Color(red: 1, green: 0.75, blue: 0.3)
        default: return .white
        }
    }
}
