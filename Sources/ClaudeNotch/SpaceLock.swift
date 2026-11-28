import AppKit

/// Keeps the notch panel perfectly still while you swipe between Spaces or open
/// Mission Control.
///
/// Even with `.canJoinAllSpaces` + `.stationary`, macOS slides or hides windows
/// for a moment during a Space switch. Putting the panel in a dedicated window-server
/// Space with an absolute level takes it out of that animation entirely (the same
/// approach notch utilities like boring.notch use).
///
/// These CoreGraphics/SkyLight calls are private, so they're looked up at runtime. If any is
/// missing on a future macOS, this does nothing and the panel just keeps its
/// normal collection behaviour.
@MainActor
final class SpaceLock {
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias CreateFn = @convention(c) (Int32, Int, CFDictionary?) -> UInt64
    private typealias LevelFn = @convention(c) (Int32, UInt64, Int) -> Void
    private typealias ShowFn = @convention(c) (Int32, CFArray) -> Void
    private typealias AddFn = @convention(c) (Int32, CFArray, CFArray) -> Void

    private let connection: Int32
    private let space: UInt64
    private let add: AddFn

    /// Nil when the private functions aren't available.
    init?() {
        // CoreGraphics exports these (backed by SkyLight); AppKit already links it.
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        func load<T>(_ name: String, as: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let conn = load("_CGSDefaultConnection", as: ConnFn.self),
              let create = load("CGSSpaceCreate", as: CreateFn.self),
              let setLevel = load("CGSSpaceSetAbsoluteLevel", as: LevelFn.self),
              let show = load("CGSShowSpaces", as: ShowFn.self),
              let add = load("CGSAddWindowsToSpaces", as: AddFn.self)
        else { return nil }

        connection = conn()
        space = create(connection, 1, nil)
        guard space != 0 else { return nil }
        setLevel(connection, space, 2_147_483_647) // above every normal Space
        show(connection, [NSNumber(value: space)] as CFArray)
        self.add = add
    }

    /// Moves the window into the locked Space. Call after the window is on screen.
    @discardableResult
    func attach(_ window: NSWindow) -> Bool {
        let id = window.windowNumber
        guard id > 0 else { return false }
        add(connection, [NSNumber(value: id)] as CFArray, [NSNumber(value: space)] as CFArray)
        return true
    }

    var spaceID: UInt64 { space }
}
