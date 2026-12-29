import Foundation

/// Timers a Claude Code session has set for itself: scheduled jobs (CronCreate) and the next
/// round of a self-paced loop (ScheduleWakeup). They only run while the session's process does,
/// so an org change stops them, and Desktop's log does not count them as "live tasks". Claude
/// Code finds them again in the transcript when the session is opened, so opening it is enough.
enum Timers {
    /// What the results of the three tools hold, for finding them without reading the whole file.
    private static let marks = ["\"humanSchedule\"", "Cancelled job ", "\"scheduledFor\""]

    /// Whether a session with these transcript lines had a timer still to come at `at`.
    /// A fork's transcript starts with its parent's lines, and the parent's timers run in it too.
    static func pending(_ lines: [String], at: Date) -> Bool {
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ ms: Any?) -> Date? { (ms as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        /// Job id → when it ends.
        var jobs: [String: Date] = [:]
        var wakeup: Date?
        for line in lines {
            // A compaction keeps copies of old results, without `toolUseResult`.
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  (obj["isSidechain"] as? Bool) != true, let result = obj["toolUseResult"] as? [String: Any] else { continue }
            if let next = result["scheduledFor"] {
                wakeup = (result["stopped"] as? Bool) == true ? nil : date(next)
            } else if let id = result["id"] as? String {
                if result["humanSchedule"] == nil {
                    jobs[id] = nil
                } else if (result["recurring"] as? Bool) == false {
                    jobs[id] = date(result["nextFireAt"]) ?? .distantPast
                } else {
                    let age = (result["maxAgeMs"] as? NSNumber)?.doubleValue ?? 0
                    let made = (obj["timestamp"] as? String).flatMap { iso.date(from: $0) } ?? .distantPast
                    jobs[id] = age > 0 ? made.addingTimeInterval(age / 1000) : .distantFuture
                }
            }
        }
        return jobs.values.contains { $0 > at } || (wakeup ?? .distantPast) > at
    }

    static func pending(transcript: String?, at: Date) -> Bool {
        guard let transcript else { return false }
        return pending(DesktopLog.lines(in: URL(fileURLWithPath: transcript), holding: marks), at: at)
    }
}
