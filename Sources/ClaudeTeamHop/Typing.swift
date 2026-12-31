import AppKit

/// Whether someone is typing. The relay brings session after session to the front of Desktop,
/// and Desktop to the front of the screen: whatever is being typed then lands in the prompt box
/// just opened (12-30 23:44: two boxes got stray letters, and the relay leaves a box with text
/// alone).
enum Typing {
    /// Seconds since the last key press.
    static func idle() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    /// Waits until no key has been pressed for `quiet` seconds, at most `limit` seconds; false
    /// when the typing went on that long.
    @discardableResult
    static func waitForPause(_ quiet: TimeInterval = 3, limit: TimeInterval = 60, idle: () -> TimeInterval = Typing.idle,
                             sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Bool {
        var waited: TimeInterval = 0
        while idle() < quiet {
            if waited >= limit { return false }
            sleep(0.5)
            waited += 0.5
        }
        return true
    }
}
