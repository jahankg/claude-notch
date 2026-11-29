import ApplicationServices
import Foundation

/// Finds Claude's windows even when the normal Accessibility API can't see them.
///
/// `kAXChildrenAttribute` / `kAXWindowsAttribute` only list windows on the current
/// Space. When Claude's window is on another Space (or in full screen) they come
/// back empty, even though Chromium keeps the window's accessibility tree alive.
/// HIServices' private `_AXUIElementCreateWithRemoteToken` can build an element for
/// a window from its id, so we try ids 0..<N once and remember the ones that are
/// real windows. The same technique is used by alt-tab-macos.
enum WindowFinder {
    @_silgen_name("_AXUIElementCreateWithRemoteToken")
    private static func createWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

    /// Element for window `id` of process `pid` (nil if there is no such element).
    static func element(pid: pid_t, id: UInt64) -> AXUIElement? {
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(4..<8, with: withUnsafeBytes(of: Int32(0)) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) }) // "coco"
        token.replaceSubrange(12..<20, with: withUnsafeBytes(of: id) { Data($0) })
        return createWithRemoteToken(token as CFData)?.takeRetainedValue()
    }

    /// Ids of `pid`'s standard windows, found by trying every id below `limit`.
    static func discover(pid: pid_t, limit: UInt64 = 1500) -> [UInt64] {
        (0..<limit).filter { id in
            guard let el = element(pid: pid, id: id) else { return false }
            return isStandardWindow(el)
        }
    }

    static func isStandardWindow(_ el: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &value) == .success else { return false }
        return value as? String == "AXStandardWindow"
    }
}
