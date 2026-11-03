import SwiftUI

/// Small circular progress indicator for the left wing.
/// Pass a value from 0 to 1 for real progress, or nil for an indeterminate spinner.
struct ProgressRing: View {
    var progress: Double?
    var lineWidth: CGFloat = 2
    var color: Color = .white

    var body: some View {
        ZStack {
            // Faint full track behind the arc.
            Circle().stroke(color.opacity(0.18), lineWidth: lineWidth)

            if let progress {
                Circle()
                    .trim(from: 0, to: max(0.02, min(progress, 1)))
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: progress)
            } else {
                // Driven by the clock rather than a repeating animation, so it never
                // fights with the island's spring animations.
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(t.truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }
        // Keep the stroke inside the frame so the ring lines up with text in the other wing.
        .padding(lineWidth / 2)
    }
}
