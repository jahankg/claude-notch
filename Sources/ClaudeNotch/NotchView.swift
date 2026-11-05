import SwiftUI

/// The black island outline: square top edge that flares outward into the menu
/// bar (like the real notch), with rounded bottom corners.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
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
        let shape = NotchShape(topRadius: r.top, bottomRadius: r.bottom)

        ZStack(alignment: .top) {
            shape.fill(Color.black)
            content
                .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: size.width + 2 * r.top, height: size.height)
        .clipShape(shape)
        .opacity(model.isVisible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Content per state

    @ViewBuilder private var content: some View {
        VStack(spacing: 0) {
            topRow.frame(height: model.geometry.notchHeight)
            switch model.state {
            case .working:
                if model.showsStepText { hoverDetail.transition(.opacity) }
            default:
                EmptyView()
            }
        }
    }

    /// What hover reveals: the current step.
    private var hoverDetail: some View {
        Text(hoverLine)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.white.opacity(0.75))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: NotchMetrics.hoverExtra - 6)
            .padding(.horizontal, 16)
    }

    private var hoverLine: String {
        if case .working(let step, _, _) = model.state { return step }
        return ""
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
                .transition(.opacity)
        case .done:
            CheckmarkBadge()
                .frame(width: 16, height: 16)
                .transition(.opacity)
        case .idle:
            Color.clear
        }
    }

    @ViewBuilder private var rightWing: some View {
        switch model.state {
        case .working(_, _, let startedAt):
            ElapsedText(since: startedAt).transition(.opacity)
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
