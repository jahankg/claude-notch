import SwiftUI

/// The tick itself, drawn as one open path so it can be "written in" with `trim`.
struct CheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.53))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.69))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.73, y: rect.minY + rect.height * 0.35))
        return p
    }
}

/// Apple Pay-style "done" badge: the ring closes, then the check draws in with a spring.
struct CheckmarkBadge: View {
    var color: Color = Color(red: 0.2, green: 0.84, blue: 0.4)
    var lineWidth: CGFloat = 2

    @State private var ring: CGFloat
    @State private var check: CGFloat
    private let animated: Bool

    init(animated: Bool = true) {
        self.animated = animated
        // When not animating (still renders), start fully drawn.
        _ring = State(initialValue: animated ? 0 : 1)
        _check = State(initialValue: animated ? 0 : 1)
    }

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: ring)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            CheckmarkShape()
                .trim(from: 0, to: check)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .padding(lineWidth / 2) // stroke stays inside the frame, matching ProgressRing
        .onAppear {
            guard animated else { return }
            withAnimation(.easeOut(duration: 0.35)) { ring = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.65)) { check = 1 }
            }
        }
    }
}
