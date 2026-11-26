import Foundation
import Intents

/// Whether a Focus (Do Not Disturb, Work, Sleep…) is on, through Apple's public
/// Focus Status API. macOS asks once ("ClaudeNotch would like to know your Focus
/// status"). If that's declined, or this isn't a bundled ClaudeNotch.app (a bare
/// `swift build` binary can't ask), we can't tell and the notch behaves normally.
@MainActor
final class FocusWatcher {
    private(set) var isFocused = false

    /// Asking needs NSFocusStatusUsageDescription in Info.plist; without it macOS would kill us.
    private var canAsk: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSFocusStatusUsageDescription") != nil
    }

    func start() {
        guard canAsk else { return }
        let center = INFocusStatusCenter.default
        if center.authorizationStatus == .notDetermined {
            center.requestAuthorization { _ in }
        }
        // macOS doesn't notify apps of Focus changes, so check every few seconds (cheap).
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        let center = INFocusStatusCenter.default
        guard center.authorizationStatus == .authorized else { isFocused = false; return }
        isFocused = center.focusStatus.isFocused ?? false
    }
}
