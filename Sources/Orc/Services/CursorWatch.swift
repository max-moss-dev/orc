import AppKit
import ObjectiveC

/// Finds what makes the mouse pointer blink: logs (debug level) every pointer change that happens while the mouse
/// is not moving, with the code that made it. A pointer that changes on its own is the blink users see.
enum CursorWatch {
    private static var lastName = ""
    private static var lastLocation = NSPoint(x: -1, y: -1)
    private static var logged: [Date] = []

    static func install() {
        guard let original = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.set)),
              let watched = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.orcWatchedSet)) else { return }
        method_exchangeImplementations(original, watched)
    }

    static func name(of cursor: NSCursor) -> String {
        switch cursor {
        case .arrow: return "arrow"
        case .pointingHand: return "hand"
        case .iBeam: return "text"
        case .resizeLeftRight: return "resize-left-right"
        case .resizeUpDown: return "resize-up-down"
        case .openHand: return "open-hand"
        case .closedHand: return "closed-hand"
        case .crosshair: return "crosshair"
        case .operationNotAllowed: return "not-allowed"
        default: return "other(\(Int(cursor.hotSpot.x)),\(Int(cursor.hotSpot.y)))"
        }
    }

    static func note(_ cursor: NSCursor) {
        let name = name(of: cursor)
        let location = NSEvent.mouseLocation
        defer { lastName = name; lastLocation = location }
        guard name != lastName, location == lastLocation else { return }
        let now = Date()
        logged = logged.filter { now.timeIntervalSince($0) < 60 }
        guard logged.count < 40 else { return }
        logged.append(now)
        let callers = Thread.callStackSymbols.dropFirst(3).prefix(8).map { frame in
            frame.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).prefix(1).joined()
        }.joined(separator: " < ")
        LogStore.shared.record(.debug, source: "host", "Pointer changed without mouse movement: \(lastName) -> \(name), by \(callers)")
    }
}

extension NSCursor {
    /// After `CursorWatch.install()` this is the original `set`, and `set` runs this.
    @objc func orcWatchedSet() {
        orcWatchedSet()
        CursorWatch.note(self)
    }
}
