import XCTest
@testable import ClaudeTeamHop

/// 12-29: a session that polls every 10 minutes by a cron job was idle between two rounds when
/// the team changed. Desktop's log names only sessions with "live tasks", which cron jobs are
/// not, so the relay left it closed and the polling stood still for 6h20m, until it was opened.
final class TimerRelayTests: XCTestCase {
    private let cut = ISO8601DateFormatter().date(from: "2026-01-10T12:00:00Z")!
    private func ms(_ minutes: Double) -> Int { Int((cut.timeIntervalSince1970 + minutes * 60) * 1000) }

    private func line(_ result: String, at stamp: String = "2026-01-10T09:00:00.000Z", more: String = "") -> String {
        #"{"type":"user","timestamp":"\#(stamp)","isSidechain":false\#(more),"toolUseResult":\#(result)}"#
    }
    private func job(_ id: String, recurring: Bool = true, next: Double = 5, maxAgeMs: Int = 2_592_000_000,
                     at stamp: String = "2026-01-10T09:00:00.000Z") -> String {
        line(#"{"id":"\#(id)","humanSchedule":"Every 10 minutes","recurring":\#(recurring),"durable":false,"nextFireAt":\#(ms(next)),"maxAgeMs":\#(maxAgeMs)}"#, at: stamp)
    }
    private func wakeup(_ minutes: Double) -> String { line(#"{"scheduledFor":\#(ms(minutes)),"clampedDelaySeconds":1200,"wasClamped":false}"#) }

    func testARepeatingJobIsPendingUntilItIsCancelled() {
        XCTAssertFalse(Timers.pending([], at: cut))
        XCTAssertTrue(Timers.pending([job("a1")], at: cut))
        XCTAssertFalse(Timers.pending([job("a1"), line(#"{"id":"a1"}"#)], at: cut))
        XCTAssertTrue(Timers.pending([job("a1"), line(#"{"id":"a1"}"#), job("b2")], at: cut))
    }

    func testARepeatingJobEndsAtItsAge() {
        let day = 86_400_000
        XCTAssertFalse(Timers.pending([job("a1", maxAgeMs: 7 * day, at: "2026-01-02T09:00:00.000Z")], at: cut))
        XCTAssertTrue(Timers.pending([job("a1", maxAgeMs: 30 * day, at: "2026-01-02T09:00:00.000Z")], at: cut))
        XCTAssertTrue(Timers.pending([job("a1", maxAgeMs: 0, at: "2025-06-02T09:00:00.000Z")], at: cut), "0 is never")
    }

    func testAOneTimeJobIsPendingUntilItsTime() {
        XCTAssertTrue(Timers.pending([job("a1", recurring: false, next: 30)], at: cut))
        XCTAssertFalse(Timers.pending([job("a1", recurring: false, next: -30)], at: cut))
    }

    func testTheLatestLoopWakeupCounts() {
        XCTAssertTrue(Timers.pending([wakeup(-40), wakeup(10)], at: cut))
        XCTAssertFalse(Timers.pending([wakeup(-10)], at: cut))
        let stop = line(#"{"scheduledFor":0,"clampedDelaySeconds":0,"wasClamped":false,"stopped":true,"cancelledWakeups":1}"#)
        XCTAssertFalse(Timers.pending([wakeup(10), stop], at: cut))
    }

    /// Text that quotes a job, the copy a compaction keeps, and a subagent's own timers.
    func testOnlyTheSessionsOwnResultsCount() {
        XCTAssertFalse(Timers.pending([
            #"{"type":"assistant","timestamp":"2026-01-10T09:00:00.000Z","message":{"content":"humanSchedule nextFireAt"}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"Scheduled recurring job a1. humanSchedule"}]}}"#,
            #"{"type":"user","timestamp":"2026-01-10T09:00:00.000Z","isSidechain":true,"toolUseResult":{"id":"a1","humanSchedule":"x","recurring":true,"maxAgeMs":0}}"#,
            #"{"type":"user","toolUseResult":"humanSchedule"#,
        ], at: cut))
    }

    func testSessionsTheSwitchClosedAreRead() {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func log(_ s: TimeInterval, _ text: String) -> String { f.string(from: cut.addingTimeInterval(s)) + " [info] " + text }
        let lines = [
            log(-90, "Session local_aa query iterator completed"),
            log(0, "[LocalSessionManager] Org changed from org-a to org-b, reinitializing sessions"),
            log(1, "Session local_bb query iterator completed"),
            log(2, "Session local_cc query iterator completed"),
            log(2, "Session local_cc query iterator completed"),
            log(60, "Session local_dd query iterator completed"),
        ]
        XCTAssertEqual(DesktopLog.closedSessions(in: lines, at: cut), ["local_bb", "local_cc"])
    }

    func testClosedSessionsWithTimersAreContinued() {
        let found: [(id: String, reason: String)] = [("local_a", "tasks")]
        let all = Switcher.adding(timersOf: ["local_a", "local_b", "local_c"], to: found) { $0 != "local_c" }
        XCTAssertEqual(all.map(\.id), ["local_a", "local_b"])
        XCTAssertEqual(all.map(\.reason), ["tasks", "timers"])
    }

    /// Claude Code brings the timers back itself when the session opens; one more would run twice.
    func testNoMessageAsksForTimersToBeSetUpAgainBlindly() {
        for reason in ["timers", "tasks", "turn", "limit"] {
            let text = Relay.message(from: "A", to: "B", reason: reason, pages: "")
            XCTAssertTrue(text.contains("CronList"), reason)
            XCTAssertTrue(text.contains("不要重建"), reason)
            XCTAssertFalse(text.contains("定时检查请按原来的设置重新打开"), reason)
        }
        let timers = Relay.message(from: "A", to: "B", reason: "timers", pages: "")
        XCTAssertFalse(timers.contains("请沿着刚才的内容继续"), "nothing was cut off")
        XCTAssertTrue(timers.contains("补"), "the round it missed")
    }
}
