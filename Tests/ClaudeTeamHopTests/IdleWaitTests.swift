import XCTest
@testable import ClaudeTeamHop

/// When an automatic switch is due: go at once, or wait for running turns to end.
final class IdleWaitTests: XCTestCase {
    let policy = Policy(fiveHourSwitchAt: 90, weeklySwitchAt: 95, targetFiveHourMax: 70, targetWeeklyMax: 85,
                        idleWaitMax: 600, noWaitAt: 97)

    func usage(_ fiveHour: Double, weekly: Double = 40, error: String? = nil) -> OrgUsage {
        OrgUsage(orgUuid: "org", name: "Team", fiveHour: UsageWindow(utilization: fiveHour, resetsAt: nil),
                 sevenDay: UsageWindow(utilization: weekly, resetsAt: nil), error: error, fetchedAt: Date())
    }

    func testNothingRunningSwitchesAtOnce() {
        XCTAssertEqual(policy.idleVerdict(running: [], waited: 0, usage: usage(90)), .go(note: nil))
    }

    func testRunningTurnsHoldTheSwitch() {
        XCTAssertEqual(policy.idleVerdict(running: ["a", "b"], waited: 0, usage: usage(90)), .wait)
        XCTAssertEqual(policy.idleVerdict(running: ["a"], waited: 599, usage: usage(96.9)), .wait)
    }

    func testSwitchesOnceTheTurnsEnd() {
        XCTAssertEqual(policy.idleVerdict(running: [], waited: 95, usage: usage(91)), .go(note: "等了 1m35s，会话都跑完了"))
    }

    func testGivesUpWhenTheWaitRunsOut() {
        XCTAssertEqual(policy.idleVerdict(running: ["a"], waited: 600, usage: usage(93)), .go(note: "等满 10m0s，还有 1 个会话在跑：「a」"))
    }

    func testStopsWaitingCloseToTheLimit() {
        XCTAssertEqual(policy.idleVerdict(running: ["a", "b", "c"], waited: 30, usage: usage(97)), .go(note: "用量到 97%，不再等，还有 3 个会话在跑：「a」「b」「c」"))
        XCTAssertEqual(policy.idleVerdict(running: ["a"], waited: 30, usage: usage(60, weekly: 98)), .go(note: "用量到 98%，不再等，还有 1 个会话在跑：「a」"))
    }

    func testUnreadableUsageDoesNotEndTheWait() {
        XCTAssertEqual(policy.idleVerdict(running: ["a"], waited: 30, usage: usage(0, weekly: 0, error: "HTTP 500")), .wait)
        XCTAssertEqual(policy.idleVerdict(running: ["a"], waited: 30, usage: nil), .wait)
    }

    func testWaitingCanBeTurnedOff() {
        var off = policy
        off.idleWaitMax = 0
        XCTAssertEqual(off.idleVerdict(running: ["a", "b"], waited: 0, usage: usage(90)), .go(note: "还有 2 个会话在跑（没开等待）：「a」「b」"))
    }

    func testConfigDefaultsAndOverrides() throws {
        let old = try JSONDecoder().decode(Config.self, from: Data(#"{"teams":[]}"#.utf8))
        XCTAssertEqual(old.policy.idleWaitMax, 600)
        XCTAssertEqual(old.policy.noWaitAt, 97)
        let set = try JSONDecoder().decode(Config.self, from: Data(#"{"teams":[],"idleWaitMinutes":0,"noWaitAt":95}"#.utf8))
        XCTAssertEqual(set.policy.idleWaitMax, 0)
        XCTAssertEqual(set.policy.noWaitAt, 95)
    }
}

/// Which sessions count as mid-turn, read from Desktop's session records.
final class RunningSessionsTests: XCTestCase {
    var root: URL!
    let now = Date()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("teamhop-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func write(_ org: String, _ id: String, _ record: [String: Any], modified: Date? = nil) throws {
        let dir = root.appendingPathComponent("account").appendingPathComponent(org)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("local_\(id).json")
        try JSONSerialization.data(withJSONObject: record).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    func ms(_ secondsAgo: TimeInterval) -> Double { (now.timeIntervalSince1970 - secondsAgo) * 1000 }

    func testOnlyLiveTurnsInTheCurrentOrgCount() throws {
        let floor = now.addingTimeInterval(-3600)   // Desktop started, or last changed org, an hour ago
        try write("here", "short", ["title": "Short turn", "turnOpenAt": ms(30)])
        try write("here", "long", ["title": "Long turn", "turnOpenAt": ms(1500)])
        try write("here", "idle", ["title": "Idle"])
        try write("here", "leftover", ["title": "Cut off before the last org change", "turnOpenAt": ms(7200)])
        try write("here", "archived", ["title": "Archived", "turnOpenAt": ms(30), "isArchived": true])
        try write("here", "stale-file", ["title": "Not written since", "turnOpenAt": ms(30)], modified: now.addingTimeInterval(-7200))
        try write("elsewhere", "other", ["title": "Other team", "turnOpenAt": ms(30)])

        let running = Sessions.running(in: "here", after: floor, root: root)
        XCTAssertEqual(running.map(\.id), ["local_long", "local_short"])
        XCTAssertEqual(running.map(\.title), ["Long turn", "Short turn"])
        XCTAssertEqual(running[0].since.timeIntervalSince1970, now.timeIntervalSince1970 - 1500, accuracy: 1)
    }

    func testNothingRunningInAnEmptyOrUnknownOrg() {
        XCTAssertTrue(Sessions.running(in: "nowhere", after: .distantPast, root: root).isEmpty)
    }
}
