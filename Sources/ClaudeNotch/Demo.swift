import Foundation

/// Loops through every state so the UI can be seen without Claude running:
/// idle → working (spinner, then progress 0→1) → done → idle → permission → idle.
@MainActor
final class DemoDriver {
    private let model: NotchModel
    private var task: Task<Void, Never>?

    init(model: NotchModel) { self.model = model }

    var isRunning: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled, let self { await self.cycle() }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        model.set(.idle)
    }

    private func cycle() async {
        model.set(.idle)
        await pause(1.5)

        let start = Date()
        model.set(.working(step: "Thinking…", progress: nil, startedAt: start))
        await pause(2)
        // ~6 seconds of real progress.
        for i in 0...20 {
            guard !Task.isCancelled else { return }
            model.set(.working(step: "Using Google Calendar…", progress: Double(i) / 20, startedAt: start))
            await pause(0.3)
        }

        model.set(.done)
        await pause(2.3)
        model.set(.idle)
        await pause(1.2)

        guard !Task.isCancelled else { return }
        model.set(.permission(title: "Claude wants to access a folder", detail: "~/Downloads"))
        await pause(5)
        model.set(.idle)
        await pause(1.5)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
